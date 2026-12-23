# BleepMic

[English](README.md) | **繁體中文**

輕量級 macOS 選單列即時消音工具：在語音通話時，按住全域快捷鍵 **`⌥⌘B`**，立刻切斷你的實體麥克風並以逼逼聲（1000 Hz 柔削頂正弦波）取代輸出到虛擬麥克風，同時在你的耳機播放監聽音。

- **不需輔助使用權限**：使用 Carbon `RegisterEventHotKey` 監聽按下與放開（Push-to-Bleep）。
- **不需自行安裝核心驅動**：搭配現成的 `BlackHole 2ch` 虛擬音訊裝置即可。
- **不干擾通話軟體**：走 macOS 系統層路由，適用 Discord、Zoom、FaceTime 等所有語音軟體。
- **避開藍牙 HFP 陷阱**：記住上次選擇的裝置；沒有紀錄時優先選取內建麥克風，避免誤抓藍牙耳機麥克風導致切換成 HFP 低音質模式。
- **獨立消音音量滑桿**：可分別調整「輸出給對方」與「自己監聽」的逼逼聲音量（上限 50%，預設 20%）。
- **休眠／闔蓋自動停止**：系統休眠或筆電闔蓋時自動停止路由，避免背景常駐（可在選單中開關）。
- **動態裝置追蹤與自動重綁**：監聽 CoreAudio 裝置異動與系統喚醒，改以裝置 UID 對應並於開啟選單／啟動路由時自動刷新；藍牙重連或 iPhone 接續互通麥克風在無線／USB 之間切換造成裝置 ID 變動時能自動銜接。
- **內建輕量診斷日誌**：自動輪替寫入 `~/Library/Logs/BleepMic/bleepmic.log`，可從選單列直接「打開日誌檔…」。
- **極簡選單列 UI**：固定寬度 SF Symbols 圖示（待機 `microphone.badge.xmark.fill`／路由中 `microphone.fill`／消音中 `microphone.slash.fill`）。

## 環境需求

- macOS 15+（編譯目標為 macOS 14.0，但選單列 SF Symbols 名稱需 macOS 15 以上才能完整顯示）
- Xcode Command Line Tools（`xcode-select --install`）
- [BlackHole 2ch](https://existential.audio/blackhole/)：`brew install --cask blackhole-2ch`

> 安裝 BlackHole 2ch 後，若音訊裝置列表未立即出現，可在終端機執行 `sudo killall coreaudiod`（SIP 啟用時 `launchctl kickstart` 會被阻擋），或直接重新開機。

## 建置與執行

```bash
chmod +x build.sh
./build.sh
open ~/Applications/BleepMic.app
```

第一次點擊「啟動路由」時，macOS 會要求麥克風權限，請按允許。

## 使用方式

1. 點右上角選單列圖示，確認裝置設定：
   - **實體麥克風**：你的真實麥克風（建議使用內建或外接麥克風，**不要**選藍牙耳機以避免切進 HFP）
   - **虛擬輸出（給通話軟體）**：`BlackHole 2ch`
   - **自己監聽（耳機/喇叭）**：你的耳機或喇叭
2. 點「**啟動路由**」。
3. 到通話軟體（例如 Discord → 語音與視訊）：
   - **輸入裝置**：改選 **`BlackHole 2ch`**
   - **輸出裝置**：維持你原本的耳機／喇叭
4. 按住 **`⌥⌘B`** 即可消音並輸出逼逼聲，放開即恢復麥克風。

## 常見問題

- **通話中逼逼聲被吃掉或變小聲**：Discord 的 Krisp 等 AI 降噪有時會把持續的單頻音當成雜訊削弱；若發生這種情況，可將雜訊抑制切回「標準」或「無」。
- **沒聲音或破音**：確認實體麥克風與 `BlackHole 2ch` 的取樣率一致（可至「音訊 MIDI 設定」調整 `BlackHole 2ch`，例如改為 `44,100 Hz`）。
- **藍牙耳機音質突然變悶（切進 HFP）**：確認 macOS「系統設定 → 聲音 → 輸入」與 `BleepMic` 的「實體麥克風」都沒有選到藍牙耳機。

## 授權

[MIT License](LICENSE)
