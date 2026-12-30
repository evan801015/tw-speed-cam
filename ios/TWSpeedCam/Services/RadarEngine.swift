import CoreLocation
import Foundation
import SwiftUI
import UIKit

@MainActor
final class RadarEngine: NSObject, ObservableObject {
    // MARK: - Published UI State
    @Published var isMonitoring: Bool = false
    @Published var isSimulating: Bool = false
    @Published var hudMode: Bool = false
    @Published var gpsStatusText: String = "待機中"
    @Published var dbVersionText: String = "載入中..."
    @Published var totalCameraCount: Int = 0

    @Published var roadMode: RoadMode = .auto
    @Published var autoInferredLevel: RoadLevel = .surface
    @Published var barometerDeltaMeters: Double = 0.0

    @Published var currentSpeedKmh: Int = 0
    @Published var currentHeading: Double? = nil
    @Published var currentAltitude: Double? = nil
    @Published var currentHorizontalAccuracy: Double? = nil
    @Published var currentAlertRadiusM: Int = 300
    @Published var currentRoadName: String? = nil
    @Published var currentRoadSpeedLimit: Int? = nil

    @Published var activeAlert: ActiveAlert? = nil
    @Published var standbyPreviewText: String = "點擊下方「開始監控」上路，或先用「模擬測試」體驗壓低音樂語音與 PiP"
    @Published var sectionTrack: SectionTrackState? = nil

    @Published var simRouteTitle: String = ""
    @Published var simSpeedKmh: Double = 70
    @Published var toastMessage: String? = nil

    @Published var settings: AppSettings {
        didSet { saveSettings() }
    }
    @Published var overrides: PersonalOverrides {
        didSet {
            saveOverrides()
            rebuildSpatialIndex()
        }
    }

    // MARK: - Services
    let audioAlerter = AudioAlerter()
    let pipManager = PiPManager()
    private let barometer = BarometerTracker()
    private let roadLimitService = RoadSpeedLimitService()
    private let locationManager = CLLocationManager()

    // MARK: - Internal Data
    private var rawCameras: [CameraPoint] = []
    private var spatialGrid: [String: [CameraPoint]] = [:]
    private let gridStep: Double = 0.02

    private var latestPos: TelemetrySnapshot? = nil
    private var prevPos: TelemetrySnapshot? = nil
    private var spokenStage: [String: Int] = [:] // 0=none, 1=approaching, 2=urgent overspeed
    private var lastUrgentOverspeedAt: [String: Date] = [:]         // 220m 內持續超速重複警告冷卻
    private var closeIntersectionChimedIds: Set<String> = []        // 闖紅燈／科技執法 150m 近距二次叮提醒
    private var lastSectionOverWarnAt: Date? = nil                  // 區間測速均速超速語音冷卻
    private var trackedApproachCameras: [String: CameraPoint] = [:] // 已接近中的執法點（供判定通過播報）
    private var trackedApproachMinDist: [String: Double] = [:]      // 該執法點曾達到的最近距離
    private var passedAnnouncedIds: Set<String> = []                // 已播報過「通過」的執法點
    private var highSpeedStreak: Int = 0
    private var elevatedClearStreak: Int = 0
    private var manualModeSetAt: Date? = nil
    private var manualModeTravelM: Double = 0
    private var stationarySince: Date? = nil
    private var lastGpsFixAt: Date? = nil
    private var gpsFreshnessTimer: Timer?
    private var toastTimer: Timer?

    // Simulator state
    private var simTimer: Timer?
    private var simWaypoints: [CLLocationCoordinate2D] = []
    private var simSegIndex: Int = 0
    private var simSegProgressM: Double = 0
    private var simAltitudeM: Double = 18

    private let settingsKey = "tw_speedcam_ios_settings_v1"
    private let overridesKey = "tw_speedcam_ios_overrides_v1"
    private let lastAutoCheckKey = "tw_speedcam_last_ota_check_v1"
    private var currentDbGeneratedAt: String = ""

    var effectiveRoadLevel: RoadLevel {
        switch roadMode {
        case .elevated: return .elevated
        case .surface: return .surface
        case .auto: return autoInferredLevel
        }
    }

    var modeBadgeText: String {
        let effStr = (effectiveRoadLevel == .elevated) ? "高架" : "平面"
        switch roadMode {
        case .auto: return "自動｜\(effStr)"
        case .elevated: return "手動｜高架"
        case .surface: return "手動｜平面"
        }
    }

    // MARK: - Init

    override init() {
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = AppSettings()
        }

        if let data = UserDefaults.standard.data(forKey: overridesKey),
           let decoded = try? JSONDecoder().decode(PersonalOverrides.self, from: data) {
            self.overrides = decoded
        } else {
            self.overrides = PersonalOverrides()
        }

        super.init()

        audioAlerter.isPiPActiveProvider = { [weak self] in
            self?.pipManager.isPiPActive ?? false
        }

        setupLocationManager()
        setupBarometer()
        loadCameraDatabase()

        // 啟動時於背景靜默檢查雲端點位更新（每 24 小時最多檢查一次，不卡啟動）
        Task { [weak self] in
            await self?.checkForAutoUpdateIfNeeded()
        }
    }

    private func setupLocationManager() {
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.pausesLocationUpdatesAutomatically = false
    }

    private func setupBarometer() {
        barometer.onDeltaUpdate = { [weak self] delta in
            Task { @MainActor in
                self?.barometerDeltaMeters = delta
            }
        }
        barometer.onRampEvent = { [weak self] event in
            Task { @MainActor in
                guard let self = self else { return }
                let manualCooldownPassed = self.manualModeSetAt.map { Date().timeIntervalSince($0) >= 25.0 } ?? true

                switch event {
                case .climbedToElevated(let delta):
                    // 僅在 350m 內確實有高架走廊且時速 >= 35 時才認定上高架（避免爬山坡或省道上坡誤切高架導致漏報平面測速！）
                    let nearElev = self.latestPos.map { self.hasNearbyElevatedCorridor(lat: $0.lat, lng: $0.lng, radiusM: 350) } ?? false
                    guard nearElev && self.currentSpeedKmh >= 35 else { break }
                    if self.roadMode == .auto {
                        self.autoInferredLevel = .elevated
                        self.showToast(String(format: "氣壓偵測爬升 +%.1fm → 自動切至高架", delta))
                    } else if self.roadMode == .surface && self.settings.autoRevertManualMode && manualCooldownPassed {
                        self.autoInferredLevel = .elevated
                        self.setRoadMode(.auto, announce: false)
                        self.showToast(String(format: "氣壓偵測上高架 (+%.1fm) → 已切回自動", delta))
                        self.audioAlerter.speak("偵測上高架，切回自動模式", urgent: false, enabled: self.settings.voiceEnabled)
                    }
                case .descendedToSurface(let delta):
                    if self.roadMode == .auto {
                        self.autoInferredLevel = .surface
                        self.showToast(String(format: "氣壓偵測下降 %.1fm → 自動切回平面", delta))
                    } else if self.roadMode == .elevated && self.settings.autoRevertManualMode && manualCooldownPassed {
                        self.autoInferredLevel = .surface
                        self.setRoadMode(.auto, announce: false)
                        self.showToast(String(format: "氣壓偵測下高架 (%.1fm) → 已切回自動", delta))
                        self.audioAlerter.speak("已離開高架，切回自動模式", urgent: false, enabled: self.settings.voiceEnabled)
                    }
                }
                self.pushPiPUpdate()
            }
        }
    }

    // MARK: - Database Loading & OTA Update

    private var cachedDbFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("cameras_ota.json")
    }

    func loadCameraDatabase() {
        // 同時讀取 OTA 快取與內建 Bundle，永遠採用較新版本（防止裝新 .ipa 時被舊版 OTA 檔蓋回舊資料！）
        var otaPayload: CameraDatabasePayload? = nil
        if FileManager.default.fileExists(atPath: cachedDbFileURL.path),
           let data = try? Data(contentsOf: cachedDbFileURL) {
            otaPayload = try? JSONDecoder().decode(CameraDatabasePayload.self, from: data)
        }

        let bundleUrl =
            Bundle.main.url(forResource: "cameras", withExtension: "json") ??
            Bundle.main.url(forResource: "cameras", withExtension: "json", subdirectory: "Resources")

        var bundlePayload: CameraDatabasePayload? = nil
        var bundleError: Error? = nil
        if let url = bundleUrl {
            do {
                let data = try Data(contentsOf: url)
                bundlePayload = try JSONDecoder().decode(CameraDatabasePayload.self, from: data)
            } catch {
                bundleError = error
            }
        }

        if let ota = otaPayload, let bdl = bundlePayload {
            if ota.generatedAt > bdl.generatedAt {
                applyDatabasePayload(ota, suffix: "OTA")
            } else {
                applyDatabasePayload(bdl, suffix: "內建")
            }
            return
        }
        if let bdl = bundlePayload {
            applyDatabasePayload(bdl, suffix: "內建")
            return
        }
        if let ota = otaPayload {
            applyDatabasePayload(ota, suffix: "OTA")
            return
        }
        if let err = bundleError {
            dbVersionText = "解碼失敗"
            standbyPreviewText = "資料庫解析錯誤：\(err.localizedDescription)"
            return
        }

        dbVersionText = "無資料庫"
        standbyPreviewText = "找不到內建 cameras.json，請確認專案資源"
    }

    private func applyDatabasePayload(_ payload: CameraDatabasePayload, suffix: String) {
        rawCameras = payload.cameras
        currentDbGeneratedAt = payload.generatedAt
        dbVersionText = "\(payload.version) (\(suffix))"
        rebuildSpatialIndex()
        standbyPreviewText = "已載入全台 \(totalCameraCount) 筆執法點位（\(payload.version)）"
    }

    /// 每次打開 App 背景自動檢查（每 24 小時一次；先抓 120 bytes 的 version.json 比對，有新版才下載完整點位）
    func checkForAutoUpdateIfNeeded() async {
        guard settings.autoUpdateEnabled else { return }
        let urlStr = settings.otaDatabaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard urlStr.hasPrefix("https://") else { return }

        let now = Date()
        if let lastCheck = UserDefaults.standard.object(forKey: lastAutoCheckKey) as? Date,
           now.timeIntervalSince(lastCheck) < 24 * 60 * 60 {
            return
        }
        UserDefaults.standard.set(now, forKey: lastAutoCheckKey)

        // 若網址結尾為 cameras.json，先用同目錄極輕量 version.json 比對版本
        if urlStr.hasSuffix("cameras.json") {
            let verUrlStr = String(urlStr.dropLast("cameras.json".count)) + "version.json"
            if let verUrl = URL(string: verUrlStr) {
                var req = URLRequest(url: verUrl, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
                req.setValue("TWSpeedCam/1.0", forHTTPHeaderField: "User-Agent")
                if let (vData, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let meta = try? JSONDecoder().decode(CameraVersionMeta.self, from: vData) {
                    if meta.generatedAt == currentDbGeneratedAt && meta.totalCount == rawCameras.count {
                        return // 已是最新版，省下下載 900KB
                    }
                }
            }
        }

        await updateDatabaseFromOTA(silent: true)
    }

    func updateDatabaseFromOTA(silent: Bool = false) async {
        let urlStr = settings.otaDatabaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: urlStr), urlStr.hasPrefix("https://") else {
            if !silent { showToast("請先在下方填入有效的 HTTPS cameras.json 網址") }
            return
        }
        if !silent { showToast("正在下載最新全台點位...") }
        do {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue("TWSpeedCam/1.0", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                if !silent { showToast("更新失敗（HTTP \(http.statusCode)）") }
                return
            }
            let payload = try JSONDecoder().decode(CameraDatabasePayload.self, from: data)
            try data.write(to: cachedDbFileURL, options: .atomic)
            applyDatabasePayload(payload, suffix: "自動更新")
            UserDefaults.standard.set(Date(), forKey: lastAutoCheckKey)
            if !silent {
                audioAlerter.playTone(.click, enabled: settings.chimeEnabled)
            }
            showToast("執法點位已更新至 \(payload.version)（共 \(payload.totalCount) 筆）")
        } catch {
            if !silent { showToast("更新失敗：\(error.localizedDescription)") }
        }
    }

    private func rebuildSpatialIndex() {
        spatialGrid.removeAll(keepingCapacity: true)
        let ignoredSet = Set(overrides.ignoredIds)
        let merged = rawCameras.filter { !ignoredSet.contains($0.id) } + overrides.customCameras
        for cam in merged {
            let key = gridKey(lat: cam.lat, lng: cam.lng)
            spatialGrid[key, default: []].append(cam)
        }
        totalCameraCount = merged.count
    }

    private func gridKey(lat: Double, lng: Double) -> String {
        let gx = Int(floor(lat / gridStep))
        let gy = Int(floor(lng / gridStep))
        return "\(gx)_\(gy)"
    }

    private func queryNearbyCameras(lat: Double, lng: Double) -> [CameraPoint] {
        let gx = Int(floor(lat / gridStep))
        let gy = Int(floor(lng / gridStep))
        var result: [CameraPoint] = []
        for dx in -1...1 {
            for dy in -1...1 {
                if let bucket = spatialGrid["\(gx + dx)_\(gy + dy)"] {
                    result.append(contentsOf: bucket)
                }
            }
        }
        return result
    }

    // MARK: - Monitoring Controls & Shortcuts URL Handling

    func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "twspeedcam" else { return }
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()

        switch host {
        case "start":
            if !isMonitoring { startMonitoring() }
        case "stop":
            stopMonitoring()
            stopSimulator()
            pipManager.stopPiP()
        case "mode":
            if path.contains("elevated") { setRoadMode(.elevated, announce: true) }
            else if path.contains("surface") { setRoadMode(.surface, announce: true) }
            else if path.contains("auto") { setRoadMode(.auto, announce: true) }
        default:
            break
        }
    }

    func toggleMonitoring() {
        if isMonitoring {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }

    func startMonitoring(silent: Bool = false) {
        if isSimulating { stopSimulator() }
        if isMonitoring { return }

        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestAlwaysAuthorization()
        } else if status == .authorizedWhenInUse {
            locationManager.requestAlwaysAuthorization()
        } else if status == .denied || status == .restricted {
            gpsStatusText = "請至 iPhone 設定開啟「永遠」定位權限"
            showToast("請到 iOS 設定 → 隱私權 → 定位服務允許存取")
            return
        }

        if status == .authorizedAlways || status == .authorizedWhenInUse {
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = true
        }

        locationManager.startUpdatingLocation()
        barometer.start()

        isMonitoring = true
        lastGpsFixAt = nil
        currentHorizontalAccuracy = nil
        startGpsFreshnessWatchdog()
        UIApplication.shared.isIdleTimerDisabled = true
        gpsStatusText = "GPS 定位中..."
        if !silent {
            audioAlerter.playTone(.click, enabled: settings.chimeEnabled)
            audioAlerter.speak("車速監控已啟動", urgent: false, enabled: settings.voiceEnabled)
        }
        pushPiPUpdate()
    }

    /// 確實停止所有背景服務（GPS、氣壓計、PiP、語音）並徹底結束 App（不留背景耗電）
    func terminateAppCompletely() {
        stopMonitoring()
        stopSimulator()
        pipManager.stopPiP()
        audioAlerter.stopAll()
        UIApplication.shared.isIdleTimerDisabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            exit(0)
        }
    }

    func stopMonitoring() {
        locationManager.stopUpdatingLocation()
        barometer.stop()
        gpsFreshnessTimer?.invalidate()
        gpsFreshnessTimer = nil
        lastGpsFixAt = nil
        currentHorizontalAccuracy = nil
        isMonitoring = false
        UIApplication.shared.isIdleTimerDisabled = false
        gpsStatusText = "待機中"
        currentSpeedKmh = 0
        activeAlert = nil
        sectionTrack = nil
        lastUrgentOverspeedAt.removeAll()
        closeIntersectionChimedIds.removeAll()
        lastSectionOverWarnAt = nil
        trackedApproachCameras.removeAll()
        trackedApproachMinDist.removeAll()
        passedAnnouncedIds.removeAll()
        standbyPreviewText = "已停止監控，共 \(totalCameraCount) 筆離線點位就緒"
        pushPiPUpdate()
    }

    func togglePiP() {
        if !pipManager.isPiPPossible {
            showToast("此裝置不支援畫中畫")
            return
        }
        pushPiPUpdate()
        pipManager.togglePiP(audioAlerter: audioAlerter)
    }

    // MARK: - Right-Edge Road Mode Override

    func setRoadMode(_ mode: RoadMode, announce: Bool = true) {
        roadMode = mode
        elevatedClearStreak = 0
        highSpeedStreak = 0
        manualModeTravelM = 0
        manualModeSetAt = (mode == .auto) ? nil : Date()

        // 手動切換時同步對齊內部推測值，確保日後交棒回自動時不會瞬間跳層
        if mode == .elevated {
            autoInferredLevel = .elevated
        } else if mode == .surface {
            autoInferredLevel = .surface
        }

        if announce {
            audioAlerter.playTone(.click, enabled: settings.chimeEnabled)
            showToast("已切換：\(mode.voiceName)")
            audioAlerter.speak("已切換\(mode.voiceName)", urgent: true, enabled: settings.voiceEnabled)
        }

        if let pos = latestPos {
            evaluateAlerts(for: pos)
            refreshRoadSpeedLimit(for: pos, force: true)
        }
        pushPiPUpdate()
    }

    var isOverCurrentRoadLimit: Bool {
        guard activeAlert == nil, let limit = currentRoadSpeedLimit else { return false }
        return currentSpeedKmh > (limit + settings.speedTolerance)
    }

    var displayedCruiseSpeedLimit: Int? {
        if let camLimit = activeAlert?.camera.speedLimit { return camLimit }
        return currentRoadSpeedLimit
    }

    private func refreshRoadSpeedLimit(for pos: TelemetrySnapshot, force: Bool = false) {
        guard settings.roadSpeedLimitEnabled else {
            currentRoadName = nil
            currentRoadSpeedLimit = nil
            return
        }
        let prefLevel = effectiveRoadLevel
        Task { [weak self] in
            guard let self = self else { return }
            if let info = await self.roadLimitService.lookupIfNeeded(
                lat: pos.lat,
                lng: pos.lng,
                preferredLevel: prefLevel,
                force: force
            ) {
                self.currentRoadName = info.roadName
                self.currentRoadSpeedLimit = info.speedLimitKmh
                self.pushPiPUpdate()
            }
        }
    }

    // MARK: - Core Radar Evaluation (防高架塞車誤切＋狀態感知自動交棒)

    private func hasNearbyElevatedCorridor(lat: Double, lng: Double, radiusM: Double = 1200) -> Bool {
        let nearby = queryNearbyCameras(lat: lat, lng: lng)
        for cam in nearby {
            if cam.resolvedRoadLevel == .elevated || cam.resolvedRoadLevel == .ramp {
                if Self.haversineMeters(lat1: lat, lng1: lng, lat2: cam.lat, lng2: cam.lng) <= radiusM {
                    return true
                }
            }
        }
        return false
    }

    private func updateSmartRoadLevel(pos: TelemetrySnapshot, prev: TelemetrySnapshot?) {
        let now = pos.timestamp
        if let p = prev {
            let step = Self.haversineMeters(lat1: p.lat, lng1: p.lng, lat2: pos.lat, lng2: pos.lng)
            if step < 500 && roadMode != .auto {
                manualModeTravelM += step
            }
        }

        // 1. 熄火／完全靜止超過 15 分鐘 → 視為行程結束，重設回「自動｜平面」
        if pos.speedKmh < 3 {
            if stationarySince == nil { stationarySince = now }
            if let s = stationarySince, now.timeIntervalSince(s) >= 15 * 60 {
                autoInferredLevel = .surface
                if roadMode != .auto && settings.autoRevertManualMode {
                    setRoadMode(.auto, announce: false)
                    showToast("已靜止超過 15 分鐘，重設為自動模式")
                }
                stationarySince = nil
                return
            }
        } else {
            stationarySince = nil
        }

        // 2. 高速巡航判定（>= 80 km/h 持續約 12~15 秒）
        if pos.speedKmh >= 80 {
            highSpeedStreak += 1
            elevatedClearStreak = 0
            if highSpeedStreak >= 12 {
                autoInferredLevel = .elevated
                if settings.autoRevertManualMode {
                    if roadMode == .elevated {
                        // 無縫交棒回「自動｜高架」：介面維持在高架，日後下匝道可自動切回
                        setRoadMode(.auto, announce: false)
                        showToast("高速穩定，已無縫交棒「自動｜高架」")
                    } else if roadMode == .surface && pos.speedKmh >= 85 {
                        setRoadMode(.auto, announce: false)
                        showToast("偵測已進入高速路段 → 切回自動模式")
                        audioAlerter.speak("偵測進入高速路段，切回自動模式", urgent: false, enabled: settings.voiceEnabled)
                    }
                }
            }
            return
        } else {
            highSpeedStreak = 0
        }

        // 3. 遠離高架走廊判定（防高架塞車誤切！高架上塞車時仍在高架走廊內，絕對不會被踢回平面）
        let inElevatedArea = hasNearbyElevatedCorridor(lat: pos.lat, lng: pos.lng, radiusM: 1200)
        if !inElevatedArea && pos.speedKmh >= 5 && pos.speedKmh < 55 {
            elevatedClearStreak += 1
            if elevatedClearStreak >= 12 {
                if roadMode == .auto && autoInferredLevel == .elevated {
                    autoInferredLevel = .surface
                    showToast("已遠離高架走廊 → 自動切回平面")
                } else if roadMode == .elevated && settings.autoRevertManualMode && manualModeTravelM >= 500 {
                    autoInferredLevel = .surface
                    setRoadMode(.auto, announce: false)
                    showToast("已離開高架區域 → 切回自動模式")
                    audioAlerter.speak("已離開高架，切回自動模式", urgent: false, enabled: settings.voiceEnabled)
                }
            }
        } else {
            elevatedClearStreak = 0
        }
    }

    private func dynamicAlertRadius(speedKmh: Double) -> Double {
        let base: Double
        if speedKmh >= 95 { base = 1000 }
        else if speedKmh >= 75 { base = 750 }
        else if speedKmh >= 50 { base = 500 }
        else { base = 300 }
        return (base * settings.distanceMultiplier).rounded()
    }

    private func shouldIncludeCamera(_ cam: CameraPoint, pos: TelemetrySnapshot) -> Bool {
        let camLvl = cam.resolvedRoadLevel
        let eff = effectiveRoadLevel

        // 交流道匝道：高架與平面模式皆保留提醒，防止上下交流道漏報
        if camLvl == .ramp { return true }

        if eff == .elevated {
            if camLvl == .elevated || camLvl == .tunnel { return true }
            if let limit = cam.speedLimit, limit >= 70, cam.type != .redLight { return true }
            // 安全防漏規則：在「自動」模式中，唯有確認高速巡航 (>= 85 km/h) 或 GPS 實測高度明確高於平面點 >= 14m 才過濾平面點，
            // 防止爬坡／快車誤判高架而靜音掉正前方的平面測速與闖紅燈！
            if roadMode == .auto {
                let confirmedAbove: Bool = {
                    guard let gpsAlt = pos.altitude,
                          let vAcc = pos.verticalAccuracy, vAcc > 0, vAcc <= 15,
                          let camAlt = cam.altitude else { return false }
                    return (gpsAlt - camAlt) >= 14
                }()
                if pos.speedKmh < 85 && !confirmedAbove {
                    return true
                }
            }
            return false
        } else {
            if roadMode == .surface && camLvl == .elevated { return false }
            if roadMode == .auto,
               camLvl == .elevated,
               let gpsAlt = pos.altitude,
               let vAcc = pos.verticalAccuracy, vAcc > 0, vAcc <= 15,
               let camAlt = cam.altitude,
               abs(gpsAlt - camAlt) >= 16 {
                return false
            }
            if roadMode == .auto, camLvl == .elevated, pos.speedKmh < 60, let limit = cam.speedLimit, limit >= 90 {
                return false
            }
            return true
        }
    }

    private func evaluateAlerts(for pos: TelemetrySnapshot) {
        let radius = dynamicAlertRadius(speedKmh: pos.speedKmh)
        currentAlertRadiusM = Int(radius)

        let candidates = queryNearbyCameras(lat: pos.lat, lng: pos.lng)
        var bestCam: CameraPoint?
        var bestDist = Double.infinity
        var bestScore = Double.infinity
        var nearestCam: CameraPoint?
        var nearestDist = Double.infinity

        for cam in candidates {
            if cam.type == .parkingTech && !settings.parkingTechEnabled { continue }
            if cam.type == .mobileLaser && !settings.mobileLaserEnabled { continue }

            let dist = Self.haversineMeters(lat1: pos.lat, lng1: pos.lng, lat2: cam.lat, lng2: cam.lng)

            if dist > radius + 350 {
                spokenStage.removeValue(forKey: cam.id)
                lastUrgentOverspeedAt.removeValue(forKey: cam.id)
                closeIntersectionChimedIds.remove(cam.id)
                passedAnnouncedIds.remove(cam.id)
                trackedApproachCameras.removeValue(forKey: cam.id)
                trackedApproachMinDist.removeValue(forKey: cam.id)
            }
            if dist > radius + 150 { continue }
            if !shouldIncludeCamera(cam, pos: pos) { continue }

            // 方向判斷 ＋ 橫向偏移過濾（避免平行支線 300m 外的點位搶走主線警報）
            var lateralM: Double = 0
            if pos.speedKmh >= 10, let heading = pos.heading, heading >= 0 {
                let toCam = Self.bearingDeg(lat1: pos.lat, lng1: pos.lng, lat2: cam.lat, lng2: cam.lng)
                let relAngle = Self.angleDiff(heading, toCam)
                // 一旦執法點落到車身後方（夾角 > 92° 且距離 >= 8m），或已確定通過，立刻跳過並關閉警示卡（不再殘留顯示正數遞增距離！）
                if passedAnnouncedIds.contains(cam.id) { continue }
                if dist >= 8 && relAngle > 92 { continue }
                if dist > 35 && relAngle > 68 { continue }
                lateralM = dist * sin(relAngle * .pi / 180.0)
                // 距離 > 130m 且橫向偏離主線 > 115m → 屬於平行別條路，先略過避免干擾主線點位
                if dist > 130 && lateralM > 115 { continue }

                // 雙向／全向點位（含地址註記「（雙向）」或「往A或B」）一律不做方向過濾；單向點位採 72° 容差
                let isBidirectional =
                    cam.direction.contains("雙向") || cam.direction.contains("全向") || cam.direction.contains("各向") || cam.direction.contains("不限") ||
                    cam.address.contains("雙向") || cam.address.contains("全向") || (cam.address.contains("往") && cam.address.contains("或"))
                if !isBidirectional && !cam.bearings.isEmpty {
                    let matchDir = cam.bearings.contains { Self.angleDiff(heading, $0) <= 72 }
                    if !matchDir { continue }
                }
            }

            if dist < nearestDist {
                nearestDist = dist
                nearestCam = cam
            }

            // 主線正前方點位優先權高於斜側面支線點位（lateralM 加權）
            let score = dist + lateralM * 1.5
            if dist <= radius && score < bestScore {
                bestScore = score
                bestDist = dist
                bestCam = cam
            }

            if cam.type == .sectionSpeed, let endLat = cam.endLat, let endLng = cam.endLng, dist <= 70, sectionTrack == nil {
                startSectionTrack(cam: cam, endLat: endLat, endLng: endLng)
            }
        }

        if sectionTrack != nil {
            updateSectionTrack(pos: pos)
        }

        if let cam = bestCam {
            let over = isOverspeed(cam: cam, speedKmh: pos.speedKmh)
            activeAlert = ActiveAlert(
                camera: cam,
                distanceMeters: bestDist,
                maxRadiusMeters: radius,
                isOverspeed: over
            )
            trackedApproachCameras[cam.id] = cam
            trackedApproachMinDist[cam.id] = min(trackedApproachMinDist[cam.id] ?? bestDist, bestDist)
            triggerAudio(for: cam, distM: bestDist, speedKmh: pos.speedKmh, over: over)
        } else {
            activeAlert = nil
            if let nc = nearestCam, nearestDist.isFinite {
                standbyPreviewText = "前方 \(Int(nearestDist))m：\(nc.address)（\(nc.type.displayName)）"
            } else {
                standbyPreviewText = "目前前方 \(Int(radius)) 公尺內無執法點位"
            }
        }

        checkPassedEnforcementPoints(pos: pos, radius: radius)
        pushPiPUpdate()
    }

    /// 偵測是否剛通過先前警報中的執法點，通過瞬間播放提示音與語音「通過」
    private func checkPassedEnforcementPoints(pos: TelemetrySnapshot, radius: Double) {
        guard !trackedApproachCameras.isEmpty else { return }
        let ids = Array(trackedApproachCameras.keys)
        for id in ids {
            guard let cam = trackedApproachCameras[id] else { continue }
            let dist = Self.haversineMeters(lat1: pos.lat, lng1: pos.lng, lat2: cam.lat, lng2: cam.lng)
            let prevMin = trackedApproachMinDist[id] ?? dist
            let newMin = min(prevMin, dist)
            trackedApproachMinDist[id] = newMin

            if dist > radius + 350 {
                trackedApproachCameras.removeValue(forKey: id)
                trackedApproachMinDist.removeValue(forKey: id)
                passedAnnouncedIds.remove(id)
                continue
            }

            guard !passedAnnouncedIds.contains(id) else { continue }
            // 需曾接近至 95 公尺內，避免提早轉彎未經過卻誤報「通過」
            guard newMin <= 95 else { continue }

            var isBehind = false
            if pos.speedKmh >= 8, let heading = pos.heading, heading >= 0, dist >= 8 {
                let toCam = Self.bearingDeg(lat1: pos.lat, lng1: pos.lng, lat2: cam.lat, lng2: cam.lng)
                if Self.angleDiff(heading, toCam) >= 88 {
                    isBehind = true
                }
            }
            let movedAway = dist >= newMin + 12

            if isBehind || movedAway {
                passedAnnouncedIds.insert(id)
                trackedApproachCameras.removeValue(forKey: id)
                trackedApproachMinDist.removeValue(forKey: id)
                if activeAlert?.camera.id == id {
                    activeAlert = nil
                }
                audioAlerter.playTone(.pass, enabled: settings.chimeEnabled)
                // 使用 urgent: true，確保即使剛講完「請減速」也能立刻打斷並清脆播報「通過」
                audioAlerter.speak("通過", urgent: true, enabled: settings.voiceEnabled)
            }
        }
    }

    private func isOverspeed(cam: CameraPoint, speedKmh: Double) -> Bool {
        guard let limit = cam.speedLimit else { return false }
        return speedKmh > Double(limit + settings.speedTolerance)
    }

    private func triggerAudio(for cam: CameraPoint, distM: Double, speedKmh: Double, over: Bool) {
        let prev = spokenStage[cam.id] ?? 0
        let now = Date()

        if prev == 0 {
            spokenStage[cam.id] = over ? 2 : 1
            if over {
                lastUrgentOverspeedAt[cam.id] = now
                audioAlerter.playTone(.danger, enabled: settings.chimeEnabled)
                audioAlerter.speak(buildAnnouncement(cam: cam, distM: distM, over: true), urgent: true, enabled: settings.voiceEnabled)
            } else {
                audioAlerter.playTone(.soft, enabled: settings.chimeEnabled)
                if !settings.quietUnderLimit || cam.type == .techEnforcement || cam.type == .redLight {
                    audioAlerter.speak(buildAnnouncement(cam: cam, distM: distM, over: false), urgent: false, enabled: settings.voiceEnabled)
                }
            }
            return
        }

        // 二次緊告（神盾級防超速機制）：由未超速變超速，或在 220m 內持續超速 → 每 4.5 秒強制急促告警直到降速！
        if over && distM <= 300 {
            let lastWarn = lastUrgentOverspeedAt[cam.id] ?? .distantPast
            if prev == 1 {
                spokenStage[cam.id] = 2
                lastUrgentOverspeedAt[cam.id] = now
                audioAlerter.playTone(.danger, enabled: settings.chimeEnabled)
                let limitText = cam.speedLimit.map { "限速 \($0)，" } ?? ""
                audioAlerter.speak("超速，\(limitText)請減速", urgent: true, enabled: settings.voiceEnabled)
            } else if distM <= 220 && now.timeIntervalSince(lastWarn) >= 4.5 {
                lastUrgentOverspeedAt[cam.id] = now
                audioAlerter.playTone(.danger, enabled: settings.chimeEnabled)
                audioAlerter.speak("請減速", urgent: true, enabled: settings.voiceEnabled)
            }
            return
        }

        // 闖紅燈／科技執法近距（150m 內）進路口前再補一聲輕提醒叮音，避免忘記路口有科技執法
        if !over && distM <= 150 && (cam.type == .redLight || cam.type == .techEnforcement) && !closeIntersectionChimedIds.contains(cam.id) {
            closeIntersectionChimedIds.insert(cam.id)
            audioAlerter.playTone(.soft, enabled: settings.chimeEnabled)
        }
    }

    private func buildAnnouncement(cam: CameraPoint, distM: Double, over: Bool) -> String {
        let roundedDist = max(50, Int((distM / 50.0).rounded()) * 50)
        var msg: String
        switch cam.type {
        case .mobileLaser:
            msg = "前方 \(roundedDist) 公尺，常有移動測速"
        case .speed:
            msg = "前方 \(roundedDist) 公尺，測速"
        case .redLight:
            msg = "前方 \(roundedDist) 公尺，闖紅燈照相"
        case .sectionSpeed:
            msg = "前方 \(roundedDist) 公尺，區間測速"
        case .techEnforcement:
            msg = "前方 \(roundedDist) 公尺，科技執法"
            if let firstItem = cam.items.first {
                let shortItem = firstItem
                    .replacingOccurrences(of: "未依標誌標線號誌行駛", with: "未依標線")
                    .replacingOccurrences(of: "未依標誌標線號誌", with: "未依標線")
                    .replacingOccurrences(of: "不停讓行人", with: "禮讓行人")
                if !shortItem.isEmpty && shortItem.count <= 8 {
                    msg += "，\(shortItem)"
                }
            }
        case .parkingTech:
            msg = "前方 \(roundedDist) 公尺，違停科技執法"
        }
        if let limit = cam.speedLimit {
            msg += "，限速 \(limit)"
        }
        if over {
            msg += "，請減速"
        }
        return msg
    }

    private func pushPiPUpdate() {
        let alert = activeAlert
        pipManager.updateState(
            PiPManager.PiPDisplayState(
                speedKmh: currentSpeedKmh,
                modeBadge: modeBadgeText,
                alertTitle: alert?.camera.type.displayName,
                alertDistanceM: alert.map { Int($0.distanceMeters) },
                speedLimit: alert?.camera.speedLimit ?? currentRoadSpeedLimit,
                isOverspeed: alert?.isOverspeed ?? isOverCurrentRoadLimit,
                isElevatedMode: effectiveRoadLevel == .elevated
            )
        )
    }

    // MARK: - Section Speed Tracking

    private func startSectionTrack(cam: CameraPoint, endLat: Double, endLng: Double) {
        let total = Self.haversineMeters(lat1: cam.lat, lng1: cam.lng, lat2: endLat, lng2: endLng)
        guard total >= 200 else { return }
        sectionTrack = SectionTrackState(
            camera: cam,
            startTime: Date(),
            traveledMeters: 0,
            lastLat: cam.lat,
            lastLng: cam.lng,
            averageSpeedKmh: currentSpeedKmh,
            remainingMeters: total
        )
        let kmStr = String(format: "%.1f", total / 1000.0)
        let limitStr = cam.speedLimit.map { "，限速 \($0)" } ?? ""
        audioAlerter.speak("已進入區間測速路段，全長 \(kmStr) 公里\(limitStr)", urgent: true, enabled: settings.voiceEnabled)
    }

    private func updateSectionTrack(pos: TelemetrySnapshot) {
        guard var st = sectionTrack, let endLat = st.camera.endLat, let endLng = st.camera.endLng else { return }
        let step = Self.haversineMeters(lat1: st.lastLat, lng1: st.lastLng, lat2: pos.lat, lng2: pos.lng)
        if step < 500 { st.traveledMeters += step }
        st.lastLat = pos.lat
        st.lastLng = pos.lng

        let elapsed = max(1.0, Date().timeIntervalSince(st.startTime))
        st.averageSpeedKmh = Int(((st.traveledMeters / elapsed) * 3.6).rounded())
        st.remainingMeters = Self.haversineMeters(lat1: pos.lat, lng1: pos.lng, lat2: endLat, lng2: endLng)
        sectionTrack = st

        // 區間測速均速超速語音提醒（每 20 秒提醒一次，手機放防水袋也能聽到）
        if let limit = st.camera.speedLimit, st.traveledMeters >= 150, st.averageSpeedKmh > limit {
            let now = Date()
            if lastSectionOverWarnAt == nil || now.timeIntervalSince(lastSectionOverWarnAt!) >= 20 {
                lastSectionOverWarnAt = now
                audioAlerter.playTone(.danger, enabled: settings.chimeEnabled)
                audioAlerter.speak("區間均速 \(st.averageSpeedKmh)，請減速", urgent: true, enabled: settings.voiceEnabled)
            }
        }

        if st.remainingMeters <= 60 {
            audioAlerter.playTone(.pass, enabled: settings.chimeEnabled)
            audioAlerter.speak("通過區間測速", urgent: false, enabled: settings.voiceEnabled)
            sectionTrack = nil
            lastSectionOverWarnAt = nil
        }
    }

    func clearSectionTrack() {
        sectionTrack = nil
    }

    // MARK: - Personal Mark & Ignore

    func markCurrentLocation(as type: CameraType = .speed) {
        guard let pos = latestPos else {
            showToast("請先啟動監控或模擬測試取得目前位置")
            return
        }
        let lvl = effectiveRoadLevel
        let limitGuess = currentRoadSpeedLimit ?? ((lvl == .elevated) ? 100 : 50)
        let bearings: [Double] = pos.heading.map { [Double(Int($0.rounded()))] } ?? []
        let dirStr = pos.heading.map { "\(Self.headingToCardinal($0))向" } ?? "雙向"
        let isLaser = (type == .mobileLaser)
        let labelPrefix = isLaser ? "雷射／移動熱點" : "自訂測速點"
        let roadLabel = currentRoadName ?? String(format: "%.5f, %.5f", pos.lat, pos.lng)

        let newCam = CameraPoint(
            id: "custom_\(Int(Date().timeIntervalSince1970))",
            type: type,
            roadLevel: lvl,
            city: isLaser ? "雷射熱點" : "個人標記",
            district: "",
            address: "\(labelPrefix)：\(roadLabel)",
            lat: (pos.lat * 1_000_000).rounded() / 1_000_000,
            lng: (pos.lng * 1_000_000).rounded() / 1_000_000,
            groundElevation: pos.altitude.map { $0.rounded() },
            altitude: pos.altitude.map { $0.rounded() },
            endLat: nil,
            endLng: nil,
            direction: dirStr,
            bearings: bearings,
            speedLimit: limitGuess,
            items: [isLaser ? "移動／雷射測速熱點" : "個人標記測速"],
            sources: ["personal_ios"]
        )
        overrides.customCameras.append(newCam)
        audioAlerter.playTone(.click, enabled: settings.chimeEnabled)
        audioAlerter.speak(isLaser ? "已標記移動雷射測速熱點" : "已標記自訂執法點", urgent: false, enabled: settings.voiceEnabled)
        showToast("已標記\(labelPrefix)（\(lvl == .elevated ? "高架" : "平面") / 限速 \(limitGuess)）")
    }

    func ignoreActiveCamera() {
        guard let cam = activeAlert?.camera else { return }
        if !overrides.ignoredIds.contains(cam.id) {
            overrides.ignoredIds.append(cam.id)
        }
        activeAlert = nil
        audioAlerter.playTone(.click, enabled: settings.chimeEnabled)
        showToast("已永久忽略：\(cam.address)")
        pushPiPUpdate()
    }

    func resetIgnoredCameras() {
        overrides.ignoredIds.removeAll()
        showToast("已清除所有忽略點位")
    }

    func exportOverridesToDocuments() -> URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let outUrl = docs.appendingPathComponent("my_overrides.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(overrides) {
            try? data.write(to: outUrl, options: .atomic)
            showToast("已匯出至「檔案」App → 車速警示 → my_overrides.json")
            return outUrl
        }
        return nil
    }

    func testVoiceAndDucking() {
        audioAlerter.playTone(.danger, enabled: settings.chimeEnabled)
        audioAlerter.speak("音訊壓低測試。前方 400 公尺，科技執法，注意未依標線行駛與闖紅燈，限速 50。", urgent: true, enabled: settings.voiceEnabled)
    }

    // MARK: - Built-in 3-Route Real Camera Simulator

    func startSimulator(scenario: SimScenario) {
        if isMonitoring { stopMonitoring() }
        guard let route = buildSimRoute(scenario: scenario) else {
            showToast("找不到合適的模擬點位")
            return
        }

        spokenStage.removeAll()
        lastUrgentOverspeedAt.removeAll()
        closeIntersectionChimedIds.removeAll()
        lastSectionOverWarnAt = nil
        trackedApproachCameras.removeAll()
        trackedApproachMinDist.removeAll()
        passedAnnouncedIds.removeAll()
        isSimulating = true
        simRouteTitle = route.title
        simWaypoints = route.waypoints
        simSegIndex = 0
        simSegProgressM = 0
        simSpeedKmh = route.speedKmh
        simAltitudeM = route.altitudeM
        gpsStatusText = "模擬行車中"
        UIApplication.shared.isIdleTimerDisabled = true

        audioAlerter.playTone(.click, enabled: settings.chimeEnabled)
        showToast("模擬啟動！可開啟 Spotify 測試自動壓低音量與右側快切鍵")

        simTimer?.invalidate()
        simTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tickSimulator()
            }
        }
        tickSimulator()
    }

    func stopSimulator() {
        simTimer?.invalidate()
        simTimer = nil
        isSimulating = false
        UIApplication.shared.isIdleTimerDisabled = false
        gpsStatusText = "待機中"
        currentSpeedKmh = 0
        activeAlert = nil
        sectionTrack = nil
        lastUrgentOverspeedAt.removeAll()
        closeIntersectionChimedIds.removeAll()
        lastSectionOverWarnAt = nil
        trackedApproachCameras.removeAll()
        trackedApproachMinDist.removeAll()
        passedAnnouncedIds.removeAll()
        standbyPreviewText = "已停止模擬"
        pushPiPUpdate()
    }

    private func buildSimRoute(scenario: SimScenario) -> (title: String, speedKmh: Double, altitudeM: Double, waypoints: [CLLocationCoordinate2D])? {
        guard !rawCameras.isEmpty else { return nil }

        switch scenario {
        case .elevatedVsSurface:
            let pool = rawCameras.filter {
                $0.resolvedRoadLevel == .elevated &&
                ($0.city.contains("臺北") || $0.city.contains("新北") || $0.city.contains("桃園")) &&
                !$0.bearings.isEmpty
            }
            var chosen = pool.first
            for ec in pool {
                if rawCameras.contains(where: { $0.resolvedRoadLevel == .surface && Self.haversineMeters(lat1: ec.lat, lng1: ec.lng, lat2: $0.lat, lng2: $0.lng) < 450 }) {
                    chosen = ec
                    break
                }
            }
            guard let c = chosen else { return nil }
            let dir = c.bearings[0]
            let back = (dir + 180).truncatingRemainder(dividingBy: 360)
            return (
                "高架/平面混測：\(c.city) \(c.address)",
                65,
                c.altitude ?? 20,
                [Self.offsetPoint(lat: c.lat, lng: c.lng, distM: 1100, bearing: back), CLLocationCoordinate2D(latitude: c.lat, longitude: c.lng), Self.offsetPoint(lat: c.lat, lng: c.lng, distM: 400, bearing: dir)]
            )

        case .freeway:
            guard let fw = rawCameras.first(where: { $0.city.contains("國道一號") && !$0.bearings.isEmpty && ($0.speedLimit ?? 0) >= 100 }) else { return nil }
            let dir = fw.bearings[0]
            let back = (dir + 180).truncatingRemainder(dividingBy: 360)
            return (
                "國道高速：\(fw.address)",
                115,
                fw.altitude ?? 45,
                [Self.offsetPoint(lat: fw.lat, lng: fw.lng, distM: 1450, bearing: back), CLLocationCoordinate2D(latitude: fw.lat, longitude: fw.lng), Self.offsetPoint(lat: fw.lat, lng: fw.lng, distM: 450, bearing: dir)]
            )

        case .cityTech:
            let techs = rawCameras.filter { $0.type == .techEnforcement && $0.city == "臺北市" && !$0.items.isEmpty }
            guard let first = techs.first ?? rawCameras.first(where: { $0.type == .techEnforcement }) else { return nil }
            let dir = first.bearings.first ?? 0
            let back = (dir + 180).truncatingRemainder(dividingBy: 360)
            var wps = [Self.offsetPoint(lat: first.lat, lng: first.lng, distM: 700, bearing: back), CLLocationCoordinate2D(latitude: first.lat, longitude: first.lng)]
            if let second = techs.first(where: { $0.id != first.id && Self.haversineMeters(lat1: first.lat, lng1: first.lng, lat2: $0.lat, lng2: $0.lng) < 2500 }) {
                wps.append(CLLocationCoordinate2D(latitude: second.lat, longitude: second.lng))
            } else {
                wps.append(Self.offsetPoint(lat: first.lat, lng: first.lng, distM: 300, bearing: dir))
            }
            return ("市區科技執法：\(first.address)", 55, first.altitude ?? 12, wps)
        }
    }

    private func tickSimulator() {
        guard isSimulating, simWaypoints.count >= 2 else { return }
        if simSegIndex >= simWaypoints.count - 1 {
            simSegIndex = 0
            simSegProgressM = 0
            spokenStage.removeAll()
        }

        let p1 = simWaypoints[simSegIndex]
        let p2 = simWaypoints[simSegIndex + 1]
        let segLen = max(1.0, Self.haversineMeters(lat1: p1.latitude, lng1: p1.longitude, lat2: p2.latitude, lng2: p2.longitude))
        simSegProgressM += (simSpeedKmh / 3.6) * 0.4

        while simSegProgressM >= segLen && simSegIndex < simWaypoints.count - 1 {
            simSegProgressM -= segLen
            simSegIndex += 1
            if simSegIndex >= simWaypoints.count - 1 { return }
        }

        let cur1 = simWaypoints[simSegIndex]
        let cur2 = simWaypoints[simSegIndex + 1]
        let heading = Self.bearingDeg(lat1: cur1.latitude, lng1: cur1.longitude, lat2: cur2.latitude, lng2: cur2.longitude)
        let pt = Self.offsetPoint(lat: cur1.latitude, lng: cur1.longitude, distM: simSegProgressM, bearing: heading)

        let snap = TelemetrySnapshot(
            lat: pt.latitude,
            lng: pt.longitude,
            speedKmh: simSpeedKmh,
            heading: heading,
            altitude: simAltitudeM,
            verticalAccuracy: 6,
            horizontalAccuracy: 5,
            timestamp: Date()
        )
        processTelemetry(snap)
    }

    private func processTelemetry(_ snap: TelemetrySnapshot) {
        let oldPos = latestPos
        prevPos = oldPos
        latestPos = snap
        currentSpeedKmh = max(0, Int(snap.speedKmh.rounded()))
        currentHeading = snap.heading
        currentAltitude = snap.altitude
        currentHorizontalAccuracy = snap.horizontalAccuracy

        updateSmartRoadLevel(pos: snap, prev: oldPos)
        evaluateAlerts(for: snap)
        refreshRoadSpeedLimit(for: snap, force: false)
    }

    private func startGpsFreshnessWatchdog() {
        gpsFreshnessTimer?.invalidate()
        gpsFreshnessTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.isMonitoring, !self.isSimulating else { return }
                let stale = self.lastGpsFixAt.map { Date().timeIntervalSince($0) >= 6.0 } ?? true
                if stale {
                    if self.currentHorizontalAccuracy != nil {
                        self.currentHorizontalAccuracy = nil
                    }
                    self.currentSpeedKmh = 0
                    self.gpsStatusText = "GPS 無訊號"
                    self.pushPiPUpdate()
                }
            }
        }
    }

    // MARK: - Helpers & Persistence

    func showToast(_ message: String) {
        toastMessage = message
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 2.8, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.toastMessage = nil
            }
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    private func saveOverrides() {
        if let data = try? JSONEncoder().encode(overrides) {
            UserDefaults.standard.set(data, forKey: overridesKey)
        }
    }

    static func headingToCardinal(_ deg: Double) -> String {
        let dirs = ["北", "東北", "東", "東南", "南", "西南", "西", "西北"]
        let idx = Int(((deg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 45.0).rounded()) % 8
        return dirs[idx]
    }

    static func haversineMeters(lat1: Double, lng1: Double, lat2: Double, lng2: Double) -> Double {
        let R = 6_371_000.0
        let dLat = (lat2 - lat1) * .pi / 180.0
        let dLng = (lng2 - lng1) * .pi / 180.0
        let a = sin(dLat / 2) * sin(dLat / 2) +
                cos(lat1 * .pi / 180.0) * cos(lat2 * .pi / 180.0) *
                sin(dLng / 2) * sin(dLng / 2)
        return R * 2.0 * atan2(sqrt(a), sqrt(1.0 - a))
    }

    static func bearingDeg(lat1: Double, lng1: Double, lat2: Double, lng2: Double) -> Double {
        let y = sin((lng2 - lng1) * .pi / 180.0) * cos(lat2 * .pi / 180.0)
        let x = cos(lat1 * .pi / 180.0) * sin(lat2 * .pi / 180.0) -
                sin(lat1 * .pi / 180.0) * cos(lat2 * .pi / 180.0) * cos((lng2 - lng1) * .pi / 180.0)
        return (atan2(y, x) * 180.0 / .pi + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return d > 180.0 ? 360.0 - d : d
    }

    static func offsetPoint(lat: Double, lng: Double, distM: Double, bearing: Double) -> CLLocationCoordinate2D {
        let R = 6_371_000.0
        let br = bearing * .pi / 180.0
        let lat1 = lat * .pi / 180.0
        let lng1 = lng * .pi / 180.0
        let dr = distM / R
        let lat2 = asin(sin(lat1) * cos(dr) + cos(lat1) * sin(dr) * cos(br))
        let lng2 = lng1 + atan2(sin(br) * sin(dr) * cos(lat1), cos(dr) - sin(lat1) * sin(lat2))
        return CLLocationCoordinate2D(latitude: lat2 * 180.0 / .pi, longitude: lng2 * 180.0 / .pi)
    }
}

// MARK: - CLLocationManagerDelegate

extension RadarEngine: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let s = manager.authorizationStatus
            if s == .authorizedAlways || s == .authorizedWhenInUse {
                manager.allowsBackgroundLocationUpdates = true
                manager.showsBackgroundLocationIndicator = true
                if self.isMonitoring {
                    manager.startUpdatingLocation()
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        // 忽略超過 8 秒的系統舊快取點（進入地下室時 iOS 常重送舊座標）
        if abs(loc.timestamp.timeIntervalSinceNow) > 8.0 { return }

        Task { @MainActor in
            guard self.isMonitoring else { return }

            // 若精度無效或太差（如 B2 地下停車場 Wi-Fi／基地台定位 > 150m），立刻反映在 GPS 強度條並歸零車速，不卡住舊滿格
            if loc.horizontalAccuracy < 0 || loc.horizontalAccuracy > 150 {
                self.currentHorizontalAccuracy = loc.horizontalAccuracy >= 0 ? loc.horizontalAccuracy : nil
                self.currentSpeedKmh = 0
                self.gpsStatusText = loc.horizontalAccuracy >= 0
                    ? "GPS 訊號弱 ±\(Int(loc.horizontalAccuracy.rounded()))m"
                    : "GPS 無訊號"
                self.pushPiPUpdate()
                return
            }

            self.lastGpsFixAt = Date()
            var speedKmh = loc.speed >= 0 ? loc.speed * 3.6 : 0
            var heading: Double? = loc.course >= 0 ? loc.course : nil

            if let prev = self.latestPos {
                let dt = loc.timestamp.timeIntervalSince(prev.timestamp)
                let dist = Self.haversineMeters(lat1: prev.lat, lng1: prev.lng, lat2: loc.coordinate.latitude, lng2: loc.coordinate.longitude)
                if loc.speed < 0 && dt > 0.5 && dist > 3 {
                    speedKmh = (dist / dt) * 3.6
                }
                if heading == nil && dist > 5 {
                    heading = Self.bearingDeg(lat1: prev.lat, lng1: prev.lng, lat2: loc.coordinate.latitude, lng2: loc.coordinate.longitude)
                }
            }
            if speedKmh < 3 { speedKmh = 0 }

            let snap = TelemetrySnapshot(
                lat: loc.coordinate.latitude,
                lng: loc.coordinate.longitude,
                speedKmh: speedKmh,
                heading: heading,
                altitude: loc.verticalAccuracy >= 0 ? loc.altitude : nil,
                verticalAccuracy: loc.verticalAccuracy >= 0 ? loc.verticalAccuracy : nil,
                horizontalAccuracy: loc.horizontalAccuracy,
                timestamp: loc.timestamp
            )
            self.gpsStatusText = "GPS ±\(Int(loc.horizontalAccuracy.rounded()))m"
            self.processTelemetry(snap)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.currentHorizontalAccuracy = nil
            self.currentSpeedKmh = 0
            self.gpsStatusText = "GPS 無訊號"
        }
    }
}
