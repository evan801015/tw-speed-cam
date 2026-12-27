import SwiftUI

struct SettingsSheet: View {
    @EnvironmentObject var engine: RadarEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                // 模擬行車測試直接整併在設定頁最上方，不需在主畫面多一顆按鈕
                Section(
                    header: Text("模擬行車測試（免出門驗收）"),
                    footer: Text("建議先打開 Spotify 或 Apple Music 播放音樂，再啟動任一條模擬路線，即可實測自動壓低音樂語音、EVA 黃／紅蜂巢警報與浮動 PiP。")
                ) {
                    ForEach(SimScenario.allCases) { scenario in
                        Button {
                            engine.startSimulator(scenario: scenario)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(scenario.title)
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(.primary)
                                Text(scenario.subtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 3)
                        }
                    }

                    if engine.isSimulating {
                        Button("停止目前模擬並恢復真實 GPS", role: .destructive) {
                            engine.stopSimulator()
                            engine.startMonitoring(silent: true)
                            dismiss()
                        }
                    }
                }

                Section(header: Text("語音與音訊壓低")) {
                    Toggle("中文語音播報（自動壓低音樂音量）", isOn: $engine.settings.voiceEnabled)
                    Toggle("警示提示音", isOn: $engine.settings.chimeEnabled)
                    Toggle("未超速時僅輕聲提示（固定測速）", isOn: $engine.settings.quietUnderLimit)
                    Button {
                        engine.testVoiceAndDucking()
                    } label: {
                        Label("立即測試壓低音樂語音", systemImage: "speaker.wave.3.fill")
                    }
                }

                Section(header: Text("執法過濾與路層")) {
                    Toggle("自動偵測目前路段速限與路名 (OSM)", isOn: $engine.settings.roadSpeedLimitEnabled)
                    Toggle("提醒移動式／雷射常出沒熱點", isOn: $engine.settings.mobileLaserEnabled)
                    Toggle("提醒違規停車科技執法", isOn: $engine.settings.parkingTechEnabled)
                    Toggle("離開高架／上高速自動交棒回「自動」（塞車不誤切）", isOn: $engine.settings.autoRevertManualMode)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("提前預警距離倍率")
                            Spacer()
                            Text(String(format: "%.1fx", engine.settings.distanceMultiplier))
                                .fontWeight(.bold)
                                .foregroundColor(.green)
                        }
                        Slider(value: $engine.settings.distanceMultiplier, in: 0.7...1.5, step: 0.1)
                    }

                    Stepper("超速寬容值：+\(engine.settings.speedTolerance) km/h", value: $engine.settings.speedTolerance, in: 0...15)
                }

                Section(header: Text("個人標記與誤報管理")) {
                    HStack {
                        Text("目前點位版本")
                        Spacer()
                        Text("\(engine.dbVersionText)（\(engine.totalCameraCount) 筆）")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("個人自訂點位")
                        Spacer()
                        Text("\(engine.overrides.customCameras.count) 筆")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("已忽略誤報點位")
                        Spacer()
                        Text("\(engine.overrides.ignoredIds.count) 筆")
                            .foregroundColor(.secondary)
                    }

                    Button("匯出個人設定至「檔案」App (my_overrides.json)") {
                        _ = engine.exportOverridesToDocuments()
                    }
                    Button("清除全部忽略點位", role: .destructive) {
                        engine.resetIgnoredCameras()
                    }
                }

                Section(header: Text("自動更新執法點資料庫 (OTA)"), footer: Text("搭配 GitHub Actions 每週排程自動抓官方最新點位；只需貼一次你倉庫的 cameras.json Raw 網址，之後開 App 每 24 小時會自動背景比對並無縫更新，個人標記與忽略清單不會被覆蓋。")) {
                    Toggle("啟動時自動背景檢查更新", isOn: $engine.settings.autoUpdateEnabled)

                    TextField("https://raw.githubusercontent.com/<帳號>/<倉庫>/main/data/cameras.json", text: $engine.settings.otaDatabaseUrl)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button("立即手動檢查並下載最新點位") {
                        Task { await engine.updateDatabaseFromOTA(silent: false) }
                    }
                }

                Section(header: Text("iPhone 捷徑自動化（上車自動開關）")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("在 iPhone「捷徑」App → 自動化 → 藍牙：")
                            .font(.system(size: 13, weight: .bold))
                        Text("• 連上車機藍牙 →「打開 URL」填：twspeedcam://start")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.green)
                        Text("• 斷開車機藍牙 →「打開 URL」填：twspeedcam://stop")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.orange)
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("設定與模擬測試")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.bold)
                }
            }
        }
    }
}
