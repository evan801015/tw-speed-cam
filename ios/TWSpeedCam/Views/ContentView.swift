import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var engine: RadarEngine
    @State private var showSettingsSheet = false
    @State private var showRoadModeMenu = false
    @State private var showMarkDialog = false
    @State private var showQuitConfirm = false

    private let evaGreen  = Color(red: 0.22, green: 0.96, blue: 0.48)
    private let evaPurple = Color(red: 0.62, green: 0.28, blue: 1.00)
    private let evaOrange = Color(red: 0.99, green: 0.56, blue: 0.18)

    private var backgroundGradient: LinearGradient {
        if engine.hudMode {
            return LinearGradient(colors: [.black, .black], startPoint: .top, endPoint: .bottom)
        }
        if engine.activeAlert?.isOverspeed == true {
            return LinearGradient(
                colors: [Color(red: 0.28, green: 0.03, blue: 0.06), Color(red: 0.04, green: 0.02, blue: 0.06)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        if engine.activeAlert != nil {
            return LinearGradient(
                colors: [Color(red: 0.20, green: 0.14, blue: 0.03), Color(red: 0.04, green: 0.04, blue: 0.08)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        // 濃郁初號機深機甲紫背景（在實機 OLED 上清晰呈現初號機風格）
        return LinearGradient(
            colors: [Color(red: 0.16, green: 0.06, blue: 0.30), Color(red: 0.09, green: 0.03, blue: 0.18), Color(red: 0.04, green: 0.02, blue: 0.09)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        ZStack {
            backgroundGradient.ignoresSafeArea()

            // 隱藏式 180x75 (12:5) 畫中畫圖層載體：與 360x150 畫面等比例，避免實機 PiP 黑屏或變形
            PiPHostView(displayLayer: engine.pipManager.displayLayer)
                .frame(width: 180, height: 75)
                .opacity(0.01)
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                topStatusBar
                ZStack {
                    GeometryReader { geo in
                        let isLandscape = geo.size.width > geo.size.height
                        mainStage(isLandscape: isLandscape)
                            .scaleEffect(x: engine.hudMode ? -1 : 1, y: 1)
                    }

                    // 展開路層選單時的背景點擊關閉層
                    if showRoadModeMenu {
                        Color.black.opacity(0.35)
                            .onTapGesture {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    showRoadModeMenu = false
                                }
                            }
                    }

                    // 左下角圓形「自動」按鍵（內縮於背景紫框內，與預覽圖 1:1 比例） ＋ 右下角同尺寸圓形路段速限牌
                    VStack {
                        Spacer()
                        HStack(alignment: .bottom) {
                            bottomLeftRoadModeControl
                            Spacer()
                            bottomRightRoadSpeedBadge
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 16)
                    }
                }
                bottomControlBar
            }

            // 底部浮動 Toast
            if let toast = engine.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color(red: 0.08, green: 0.12, blue: 0.22).opacity(0.95))
                        .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
                        .clipShape(Capsule())
                        .shadow(color: .black.opacity(0.5), radius: 10)
                        .padding(.bottom, 86)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .onAppear {
            // 開啟 App 即自動啟動 GPS 與氣壓計監控，無須手動點啟動按鈕
            if !engine.isMonitoring && !engine.isSimulating {
                engine.startMonitoring(silent: true)
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsSheet()
                .environmentObject(engine)
        }
        .confirmationDialog("選擇要標記的執法點類型", isPresented: $showMarkDialog, titleVisibility: .visible) {
            Button("⚡ 標記移動／雷射測速熱點（紅斑馬／三腳架）") {
                engine.markCurrentLocation(as: .mobileLaser)
            }
            Button("📷 標記一般固定測速點") {
                engine.markCurrentLocation(as: .speed)
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("確定要徹底關閉「車速警示」？", isPresented: $showQuitConfirm, titleVisibility: .visible) {
            Button("徹底關閉 App（停止背景定位與耗電）", role: .destructive) {
                engine.terminateAppCompletely()
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 頂部狀態列

    private var topStatusBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 10, height: 10)
                    .shadow(color: statusDotColor.opacity(0.8), radius: 4)

                Text(engine.gpsStatusText)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Text(engine.modeBadgeText)
                    .font(.system(size: 11, weight: .heavy))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(modeBadgeBg)
                    .foregroundColor(modeBadgeFg)
                    .clipShape(Capsule())

                Spacer()

                if let roadName = engine.currentRoadName, !roadName.isEmpty {
                    Text(roadName)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(white: 0.88))
                        .lineLimit(1)
                }
            }

            HStack(spacing: 8) {
                telemetryPill(headingDisplay)
                telemetryPill(altitudeDisplay)
                telemetryPill(String(format: "氣壓 %+.1fm", engine.barometerDeltaMeters))
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.45))
        .opacity(engine.hudMode ? 0.3 : 1.0)
    }

    private var statusDotColor: Color {
        if engine.isSimulating { return .purple }
        if engine.isMonitoring { return .green }
        return .gray
    }

    private var modeBadgeBg: Color {
        switch engine.roadMode {
        case .auto: return Color.green.opacity(0.22)
        case .elevated: return Color.orange.opacity(0.28)
        case .surface: return Color.cyan.opacity(0.24)
        }
    }

    private var modeBadgeFg: Color {
        switch engine.roadMode {
        case .auto: return Color(red: 0.25, green: 0.88, blue: 0.62)
        case .elevated: return Color(red: 0.99, green: 0.78, blue: 0.22)
        case .surface: return Color(red: 0.35, green: 0.80, blue: 0.99)
        }
    }

    private var headingDisplay: String {
        guard let h = engine.currentHeading else { return "--° --" }
        return "\(Int(h.rounded()))° \(RadarEngine.headingToCardinal(h))"
    }

    private var altitudeDisplay: String {
        guard let a = engine.currentAltitude else { return "海拔 --m" }
        return "海拔 \(Int(a.rounded()))m"
    }

    private func telemetryPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundColor(Color(white: 0.72))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - 主儀表顯示區（自動適應直放／橫放）

    @ViewBuilder
    private func mainStage(isLandscape: Bool) -> some View {
        if isLandscape {
            HStack(spacing: 14) {
                VStack(spacing: 10) {
                    alertCardView
                    if let sec = engine.sectionTrack {
                        sectionBannerView(sec)
                    }
                    if engine.isSimulating {
                        simulatorControlBar
                    }
                }
                .frame(maxWidth: .infinity)

                speedometerView(compact: true)
                    .frame(width: 210)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        } else {
            VStack(spacing: 10) {
                alertCardView
                if let sec = engine.sectionTrack {
                    sectionBannerView(sec)
                }
                speedometerView(compact: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if engine.isSimulating {
                    simulatorControlBar
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 4)
        }
    }

    // MARK: - 警報雷達卡

    private var alertCardView: some View {
        Group {
            if let alert = engine.activeAlert {
                let cam = alert.camera
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(cam.type.displayName)
                            .font(.system(size: 12, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(cam.type.badgeColor)
                            .clipShape(RoundedRectangle(cornerRadius: 6))

                        Text(cam.resolvedRoadLevel.displayName)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(cam.resolvedRoadLevel == .elevated ? Color.yellow : Color.cyan)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 6))

                        if !cam.direction.isEmpty {
                            Text(cam.direction)
                                .font(.system(size: 11))
                                .foregroundColor(Color(white: 0.72))
                                .lineLimit(1)
                        }

                        Spacer()

                        Button {
                            engine.ignoreActiveCamera()
                        } label: {
                            Text("✕ 忽略")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(Color(white: 0.85))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.45))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.25), lineWidth: 1))
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                        }
                    }

                    HStack(spacing: 12) {
                        // 台灣紅框圓形速限標誌（依預覽圖 1.25× 實機比例放大）
                        VStack(spacing: 3) {
                            ZStack {
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 70, height: 70)
                                Circle()
                                    .stroke(cam.speedLimit != nil ? Color.red : Color.purple, lineWidth: 7.5)
                                    .frame(width: 63, height: 63)
                                Text(cam.speedLimit.map { "\($0)" } ?? "科技")
                                    .font(.system(size: cam.speedLimit != nil ? 26 : 18, weight: .black).monospacedDigit())
                                    .foregroundColor(.black)
                            }
                            Text("速限")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(Color(white: 0.76))
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text("\(max(0, Int(alert.distanceMeters.rounded())))")
                                    .font(.system(size: 42, weight: .black).monospacedDigit())
                                    .foregroundColor(.white)
                                Text("公尺")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(Color(white: 0.85))
                                Spacer()
                                if alert.isOverspeed {
                                    Text("已超速！")
                                        .font(.system(size: 13, weight: .black))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(Color.red)
                                        .clipShape(RoundedRectangle(cornerRadius: 7))
                                }
                            }

                            Text("\(cam.city)\(cam.district) \(cam.address)")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundColor(Color(white: 0.92))
                                .lineLimit(1)

                            if !cam.items.isEmpty {
                                HStack(spacing: 5) {
                                    ForEach(cam.items.prefix(3), id: \.self) { item in
                                        Text(item)
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(Color.white.opacity(0.16))
                                            .clipShape(RoundedRectangle(cornerRadius: 5))
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                    }

                    // 接近進度條
                    GeometryReader { barGeo in
                        let pct = max(0.0, min(1.0, (alert.maxRadiusMeters - alert.distanceMeters) / max(1, alert.maxRadiusMeters)))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.15))
                            Capsule()
                                .fill(LinearGradient(colors: [.orange, .red], startPoint: .leading, endPoint: .trailing))
                                .frame(width: barGeo.size.width * pct)
                        }
                    }
                    .frame(height: 6)
                }
                .padding(14)
                .background(alert.isOverspeed ? Color(red: 0.28, green: 0.05, blue: 0.08).opacity(0.92) : Color(red: 0.19, green: 0.13, blue: 0.04).opacity(0.9))
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(alert.isOverspeed ? Color.red : Color.orange, lineWidth: 2)
                )
                .clipShape(RoundedRectangle(cornerRadius: 18))
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("EVA-01 // TEST TYPE")
                            .font(.system(size: 11.5, weight: .black, design: .monospaced))
                            .tracking(2)
                            .foregroundColor(evaGreen)
                        Spacer()
                        Text(engine.isMonitoring || engine.isSimulating ? "SYNC ACTIVE" : "STANDBY")
                            .font(.system(size: 10.5, weight: .black, design: .monospaced))
                            .tracking(1.5)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(evaPurple.opacity(0.35))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(evaPurple.opacity(0.75), lineWidth: 1))
                            .foregroundColor(Color(red: 0.90, green: 0.82, blue: 1.0))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    Text(engine.isMonitoring || engine.isSimulating ? "車速與科技執法警示就緒" : "正在啟動定位監控...")
                        .font(.system(size: 17, weight: .black))
                        .foregroundColor(.white)
                    Text(engine.standbyPreviewText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(red: 0.80, green: 0.72, blue: 0.95))
                        .lineLimit(1)
                }
                .padding(.vertical, 14)
                .padding(.leading, 18)
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.14, green: 0.06, blue: 0.28).opacity(0.95))
                .overlay(alignment: .leading) {
                    LinearGradient(
                        colors: [evaGreen, evaPurple, evaOrange],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: 5.5)
                }
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(evaPurple.opacity(0.78), lineWidth: 1.6))
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    // MARK: - 區間測速即時均速橫幅

    private func sectionBannerView(_ sec: SectionTrackState) -> some View {
        let over = sec.camera.speedLimit.map { sec.averageSpeedKmh > $0 } ?? false
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("區間測速監控中")
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundColor(.orange)
                Text(sec.camera.address)
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.82))
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text("平均時速")
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.72))
                Text("\(sec.averageSpeedKmh)")
                    .font(.system(size: 18, weight: .black).monospacedDigit())
                    .foregroundColor(over ? .red : .green)
            }
            VStack(alignment: .trailing, spacing: 1) {
                Text("剩餘")
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.72))
                Text(sec.remainingMeters >= 1000 ? String(format: "%.1fkm", sec.remainingMeters / 1000) : "\(Int(sec.remainingMeters))m")
                    .font(.system(size: 15, weight: .bold).monospacedDigit())
                    .foregroundColor(.white)
            }
            Button("結束") {
                engine.clearSectionTrack()
            }
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.orange.opacity(0.6), lineWidth: 1))
        }
        .padding(10)
        .background(Color.orange.opacity(0.18))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange.opacity(0.6), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 超大車速表（依螢幕寬高 50% 等比縮放，與預覽圖 1:1 比例完全一致）

    private func speedometerView(compact: Bool) -> some View {
        let hasAlert = (engine.activeAlert != nil)
        let isDanger = (engine.activeAlert?.isOverspeed == true)
        let ringColor: Color = {
            if isDanger || engine.isOverCurrentRoadLimit { return .red }
            if hasAlert { return Color(red: 0.98, green: 0.80, blue: 0.08) }
            return evaGreen
        }()
        let speedColor: Color = {
            if engine.hudMode {
                return (isDanger || engine.isOverCurrentRoadLimit) ? .red : evaGreen
            }
            if isDanger || engine.isOverCurrentRoadLimit { return Color(red: 1.0, green: 0.32, blue: 0.32) }
            if hasAlert { return Color(red: 0.99, green: 0.84, blue: 0.16) }
            return .white
        }()

        return GeometryReader { geo in
            // 預覽圖比例：車速圓直徑 = 儀表盒寬度的 50.3%（實機 393pt → 183pt，Pro Max 430pt → 201pt）
            let ringSize: CGFloat = compact
                ? min(148, geo.size.height * 0.72)
                : max(150, min(geo.size.width * 0.50, geo.size.height * 0.42))
            let speedFontSize = ringSize * 0.39

            ZStack {
                // 有執法點警報 → EVA 警戒（黃色慢閃）或 警告（紅色快閃）；一般巡航 → 初號機裝甲紫綠插入栓背景
                if !engine.hudMode {
                    if hasAlert {
                        EvaAlertBackdropView(isDanger: isDanger)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                    } else {
                        EvaCruiseBackdropView(
                            speedKmh: engine.currentSpeedKmh,
                            speedLimitKmh: engine.currentRoadSpeedLimit,
                            gpsAccuracyMeters: engine.currentHorizontalAccuracy,
                            isBarometerActive: engine.isMonitoring,
                            hasOsmLimit: engine.currentRoadSpeedLimit != nil,
                            ringRadius: ringSize / 2
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                    }
                }

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                hasAlert ? Color(red: 0.08, green: 0.08, blue: 0.14).opacity(0.95) : Color(red: 0.14, green: 0.06, blue: 0.28).opacity(0.96),
                                Color(red: 0.04, green: 0.02, blue: 0.09).opacity(0.98)
                            ],
                            center: .center,
                            startRadius: 8,
                            endRadius: ringSize / 2
                        )
                    )
                    .frame(width: ringSize, height: ringSize)
                    .overlay(Circle().stroke(ringColor, lineWidth: 4.2))
                    .shadow(color: ringColor.opacity(hasAlert ? 0.65 : 0.48), radius: 22)
                    .shadow(color: hasAlert ? .clear : evaPurple.opacity(0.58), radius: 38)

                VStack(spacing: 2) {
                    Text("\(engine.currentSpeedKmh)")
                        .font(.system(size: speedFontSize, weight: .black).monospacedDigit())
                        .foregroundColor(speedColor)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)

                    Text("KM/H")
                        .font(.system(size: max(11.5, ringSize * 0.075), weight: .black))
                        .tracking(2.5)
                        .foregroundColor(hasAlert ? .cyan : evaGreen)

                    Text("預警 \(engine.currentAlertRadiusM)m")
                        .font(.system(size: max(10.5, ringSize * 0.068), weight: .semibold).monospacedDigit())
                        .foregroundColor(hasAlert ? Color(white: 0.72) : Color(red: 0.80, green: 0.68, blue: 1.0))
                        .padding(.top, 1)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 模擬模式控制條

    private var simulatorControlBar: some View {
        VStack(spacing: 6) {
            HStack {
                Text(engine.simRouteTitle)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Color(red: 0.91, green: 0.83, blue: 1.0))
                    .lineLimit(1)
                Spacer()
                Button("停止模擬") {
                    engine.stopSimulator()
                }
                .font(.system(size: 12, weight: .heavy))
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.red)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 10) {
                Text("模擬車速 \(Int(engine.simSpeedKmh)) km/h")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundColor(.white)
                    .frame(width: 118, alignment: .leading)
                Slider(value: $engine.simSpeedKmh, in: 25...130, step: 5)
                    .tint(.purple)
            }
        }
        .padding(10)
        .background(Color.purple.opacity(0.25))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.purple.opacity(0.6), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 右下角純圓形路段速限圖示（62×62，對應預覽圖 15.9% 螢幕寬比例，與左下圓鈕一致）

    @ViewBuilder
    private var bottomRightRoadSpeedBadge: some View {
        if engine.settings.roadSpeedLimitEnabled {
            let limit = engine.displayedCruiseSpeedLimit
            let overRoad = engine.isOverCurrentRoadLimit
            ZStack {
                Circle()
                    .fill(limit != nil ? Color.white : Color(red: 0.07, green: 0.10, blue: 0.18).opacity(0.92))
                    .frame(width: 62, height: 62)
                Circle()
                    .stroke(limit != nil ? Color.red : Color.white.opacity(0.28), lineWidth: 6.2)
                    .frame(width: 55.5, height: 55.5)
                Text(limit.map { "\($0)" } ?? "--")
                    .font(.system(size: limit != nil ? 22 : 17, weight: .black).monospacedDigit())
                    .foregroundColor(limit != nil ? .black : Color(white: 0.6))
            }
            .shadow(color: overRoad ? Color.red.opacity(0.75) : Color.black.opacity(0.55), radius: overRoad ? 12 : 8, y: 3)
        }
    }

    // MARK: - 左下角圓形「自動」按鍵（62×62，點擊往右橫向展開同尺寸圓形選項）

    private var otherRoadModes: [RoadMode] {
        switch engine.roadMode {
        case .auto: return [.elevated, .surface]
        case .elevated: return [.surface, .auto]
        case .surface: return [.elevated, .auto]
        }
    }

    private var bottomLeftRoadModeControl: some View {
        HStack(spacing: 11) {
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                    showRoadModeMenu.toggle()
                }
            } label: {
                circleModeLabel(mode: engine.roadMode, isPrimary: true)
            }

            if showRoadModeMenu {
                ForEach(otherRoadModes, id: \.self) { mode in
                    Button {
                        engine.setRoadMode(mode, announce: true)
                        withAnimation(.easeOut(duration: 0.16)) {
                            showRoadModeMenu = false
                        }
                    } label: {
                        circleModeLabel(mode: mode, isPrimary: false)
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
        }
    }

    private func circleModeLabel(mode: RoadMode, isPrimary: Bool) -> some View {
        let bg = modeBgColor(mode)
        let fg = modeFgColor(mode)
        return VStack(spacing: 1.5) {
            Text(modeSymbol(mode))
                .font(.system(size: 14.5, weight: .bold))
            Text(mode.shortLabel)
                .font(.system(size: 14.5, weight: .black))
        }
        .frame(width: 62, height: 62)
        .background(isPrimary ? bg : Color(red: 0.08, green: 0.12, blue: 0.22).opacity(0.96))
        .foregroundColor(isPrimary ? fg : bg)
        .overlay(Circle().stroke(isPrimary ? Color.white.opacity(0.50) : bg.opacity(0.88), lineWidth: 2.2))
        .clipShape(Circle())
        .shadow(color: (isPrimary ? bg : Color.black).opacity(0.5), radius: 9, y: 3)
    }

    private func modeSymbol(_ mode: RoadMode) -> String {
        switch mode {
        case .auto: return "◎"
        case .elevated: return "▲"
        case .surface: return "▬"
        }
    }

    private func modeBgColor(_ mode: RoadMode) -> Color {
        switch mode {
        case .auto: return Color(red: 0.06, green: 0.72, blue: 0.50)
        case .elevated: return Color(red: 0.96, green: 0.62, blue: 0.04)
        case .surface: return Color(red: 0.05, green: 0.65, blue: 0.91)
        }
    }

    private func modeFgColor(_ mode: RoadMode) -> Color {
        switch mode {
        case .auto: return Color(red: 0.01, green: 0.17, blue: 0.13)
        case .elevated: return Color(red: 0.27, green: 0.10, blue: 0.01)
        case .surface: return Color(red: 0.03, green: 0.18, blue: 0.29)
        }
    }

    // MARK: - 底部主操作列（精簡 5 鍵：浮動PiP / HUD / 標記 / 設定(含模擬) / 實體關閉 App）

    private var bottomControlBar: some View {
        HStack(spacing: 8) {
            bottomToolButton(
                icon: "pip.enter",
                label: engine.pipManager.isPiPActive ? "關PiP" : "浮動PiP",
                isActive: engine.pipManager.isPiPActive
            ) {
                engine.togglePiP()
            }

            bottomToolButton(
                icon: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                label: "HUD",
                isActive: engine.hudMode
            ) {
                engine.hudMode.toggle()
                engine.showToast(engine.hudMode ? "已開啟 HUD 鏡像投影" : "已關閉 HUD 鏡像")
            }

            bottomToolButton(icon: "plus.circle", label: "標記", isActive: false) {
                showMarkDialog = true
            }

            bottomToolButton(icon: "gearshape.fill", label: "設定", isActive: engine.isSimulating) {
                showSettingsSheet = true
            }

            // 實體「關閉」按鈕：與左側按鈕統一深紫底框，僅電源圖示顯示紅色
            Button {
                showQuitConfirm = true
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "power")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(Color(red: 1.0, green: 0.28, blue: 0.30))
                    Text("關閉")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(Color(white: 0.92))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Color(red: 0.13, green: 0.06, blue: 0.26))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(evaPurple.opacity(0.48), lineWidth: 1.2))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(red: 0.08, green: 0.03, blue: 0.16).opacity(0.96))
        .overlay(alignment: .top) {
            Rectangle().fill(evaPurple.opacity(0.45)).frame(height: 1)
        }
    }

    private func bottomToolButton(icon: String, label: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                Text(label)
                    .font(.system(size: 11.5, weight: .bold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(isActive ? evaGreen.opacity(0.24) : Color(red: 0.13, green: 0.06, blue: 0.26))
            .foregroundColor(isActive ? evaGreen : Color(white: 0.92))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(isActive ? evaGreen : evaPurple.opacity(0.48), lineWidth: 1.2))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}
