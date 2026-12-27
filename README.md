# 台灣測速照相＆科技執法開放資料庫 (`tw-speed-cam`)

專為個人 iPhone 汽車測速與科技執法提醒工具建立的台灣官方開放資料管線，零第三方套件相依，直接使用 Windows 內建 PowerShell 即可一鍵更新全台最新點位。

## 專案目錄結構

- `ios/TWSpeedCam/`：**原生 SwiftUI iOS App**（真正系統級音訊壓低 `.duckOthers` 不中斷 Spotify／Apple Music、背景持續定位、氣壓高度計 `CMAltimeter` 上下高架爬升偵測、畫中畫 PiP 浮動車速小視窗、右側邊緣「自動／高架／平面」單手快切鍵、iPhone 捷徑自動化 `twspeedcam://start`）。
- `.github/workflows/build-ios-ipa.yml`：Windows 免買 Mac 專用的 **GitHub Actions 免費 macOS 雲端編譯腳本**，自動產出可安裝的 `TWSpeedCam.ipa`。
- `.github/workflows/update-cameras-weekly.yml`：**每週自動抓取全台最新官方執法點排程**（免開電腦、有異動自動更新 `data/cameras.json` 與 `data/version.json`，手機端免重編自動 OTA 更新）。
- `index.html`、`styles.css`、`app.js`、`manifest.json`、`sw.js`：網頁版 PWA 儀表板（適合在 Windows 瀏覽器快速試玩或免安裝使用）。
- `scripts/sources.json`：收錄 34 個政府開放資料來源（內政部警政署全國測速與國道點位＋各縣市科技執法／區間測速／闖紅燈／違停偵測）。
- `scripts/fetch_and_build.ps1`：一鍵抓取、自動處理 UTF-8／Big5 編碼與經緯度防呆、解析拍攝方向角（0°~359°）、補齊地表海拔與路層分類、25 公尺內空間去重與資訊整合，自動輸出 `data/cameras.json`、`data/cameras.js` 並同步至 `ios/TWSpeedCam/Resources/cameras.json`。
- `scripts/serve_local.ps1`：Windows 本機靜態預覽伺服器（`http://localhost:8080/`）。
- `data/cameras.json`：整合清洗後的離線資料庫（含 `roadLevel` 路層標籤、`groundElevation` 地表海拔、`altitude` 推估高度）。
- `data/elevation_cache.json`：地表海拔快取，避免每次更新重複查詢相同座標。
- `data/my_overrides.json`：你的個人自訂點位、路層／高度校正 (`cameraPatches`) 與誤報忽略清單（更新官方資料時不會被覆蓋）。
- `data/custom_mobile_traps.csv`：自訂國道／快速道路移動式雷射與三腳架熱點匯入檔（把常遇紅斑馬避車彎、天橋點位或車友清單填入即可隨腳本自動合併進資料庫）。
- `data/summary.json`：每次抓取的各來源筆數、路層與縣市統計報告。
- `viewer.html`：免架站本地互動地圖，雙擊開啟即可依縣市／執法類型／關鍵字檢視點位，右側邊緣內建「全部／高架／平面」快速切換按鍵。

## 原生 iOS App 雲端編譯與安裝到 iPhone（Windows 免買 Mac）

1. 在 GitHub 建立一個倉庫（建議 Private 或 Public 皆可），將本專案推上去（`.gitignore` 已排除 `data/raw/`）。
2. 到 GitHub 倉庫上方分頁點 **Actions** → 選 **Build iOS IPA (Unsigned for SideStore / AltStore)** → 點 **Run workflow**（或每次 push 都會自動跑）。
3. 等約 3～5 分鐘編譯完成，在該次執行頁面最下方 **Artifacts** 下載 `TWSpeedCam-iOS-IPA`，解壓得到 `TWSpeedCam.ipa`。
4. 安裝到自己的 iPhone（免費 Apple ID 即可，三選一）：
   - **SideStore（最推薦）**：第一次用電腦裝好 SideStore 後，以後直接在 iPhone 連 Wi-Fi 就能自動每 7 天續簽，完全不用再接電腦。
   - **Sideloadly / AltStore**：在 Windows 接上傳輸線直接拖拉 `TWSpeedCam.ipa` 簽名安裝到 iPhone。
5. 第一次開啟 App 時，請將定位權限設為 **「永遠」**（切回 Google Maps 時才能背景持續偵測）並允許 **體能活動與動作**（啟用氣壓計高架偵測）。
6. **設定上車自動開關**：打開 iPhone 內建「捷徑」App → 自動化 → 新增「藍牙」→ 選車機藍牙：
   - 連線時 → 動作選「打開 URL」→ 輸入 `twspeedcam://start`
   - 斷開時 → 動作選「打開 URL」→ 輸入 `twspeedcam://stop`

## 在 Windows 上立刻測試

1. 直接雙擊 `index.html` 用 Chrome／Edge 開啟（或執行 `powershell -ExecutionPolicy Bypass -File .\scripts\serve_local.ps1` 後開啟 `http://localhost:8080`）。
2. 點擊底部 **「模擬測試」** 選擇任一條台灣實測路線，即可測試動態預警距離、語音播報，並點擊右側邊緣 **「自動／高架／平面」** 小按鍵體驗即時路層切換。

## 部署到 iPhone 上路實測（免費 HTTPS）

> iPhone Safari 規定必須透過 **HTTPS** 網址才能開啟 GPS 定位與 PWA 離線安裝。

1. 在 GitHub 建立一個新倉庫（例如 `tw-speed-cam`），將整個資料夾推上去（**記得不要把 `data/raw/` 推上去即可**，主要檔案只有不到 2 MB）。
2. 到 GitHub 倉庫的 **Settings → Pages → Source 選擇 `main` 分支 `/ (root)`**，等 1 分鐘即取得 `https://<你的帳號>.github.io/tw-speed-cam/`。
3. 用 iPhone **Safari** 開啟該網址 → 點底部「分享」→ **「加入主畫面」**。
4. 上車後從主畫面打開「車速警示」→ 點 **「開始監控」** 並允許定位即可離線運作。

## 如何定期更新資料

在 PowerShell 執行：

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\fetch_and_build.ps1
```

## 資料欄位格式 (`data/cameras.json`)

```json
{
  "id": "tw_00001",
  "type": "speed | tech_enforcement | section_speed | red_light | parking_tech",
  "roadLevel": "elevated | surface | tunnel | bridge | ramp",
  "city": "臺北市",
  "district": "大安區",
  "address": "設置路口或路段說明",
  "lat": 25.02581,
  "lng": 121.54901,
  "groundElevation": 12.0,
  "altitude": 21.0,
  "endLat": null,
  "endLng": null,
  "direction": "北向南",
  "bearings": [180],
  "speedLimit": 50,
  "items": ["闖紅燈", "未依標線行駛"],
  "sources": ["npa_7320", "taipei_tech_135957"]
}
```

> `bearings` 為車輛行進方向角（0°=往北、90°=往東、180°=往南、270°=往西）；若為空陣列 `[]` 代表雙向或全向皆須提醒。
