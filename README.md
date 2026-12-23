# BleepMic

**English** | [繁體中文](README.zh-TW.md)

A lightweight macOS menu-bar push-to-bleep utility. Hold **`⌥⌘B`** during voice chat to cut your physical microphone and replace it with a 1000 Hz soft-clipped censor tone sent to a virtual microphone, while playing the tone to your headphones for local monitoring.

- **No Accessibility permission required**: Uses Carbon `RegisterEventHotKey` press/release events (push-to-bleep).
- **No custom kernel/HAL driver needed**: Routes through the existing `BlackHole 2ch` virtual audio device.
- **Works with any voice app**: Operates at the macOS audio layer (Discord, Zoom, FaceTime, etc.).
- **Avoids Bluetooth HFP switching**: Remembers your last selected devices and prefers the built-in mic over Bluetooth inputs on first launch.
- **Independent bleep volume sliders**: Separate sliders for virtual output (sent to others) and local monitor, each capped at 50% (default 20%).
- **Auto-stop on sleep / clamshell close**: Automatically stops audio routing when the Mac sleeps or the lid is closed (toggleable in the menu).
- **Dynamic device tracking**: Tracks devices by UID and refreshes automatically on CoreAudio device changes, wake, or menu open — smoothly rebinding when device IDs change (e.g., Bluetooth reconnects or Continuity Microphone switching between wireless and USB).
- **Built-in diagnostic log**: Lightweight rotating log at `~/Library/Logs/BleepMic/bleepmic.log`, accessible from the menu bar (`打開日誌檔…`).
- **Minimal menu-bar UI**: Fixed-width SF Symbols icons (`microphone.badge.xmark.fill` idle / `microphone.fill` routing / `microphone.slash.fill` bleeping).

## Requirements

- macOS 15+ (builds with target macOS 14.0, but the menu-bar SF Symbols names require macOS 15 or newer)
- Xcode Command Line Tools (`xcode-select --install`)
- [BlackHole 2ch](https://existential.audio/blackhole/): `brew install --cask blackhole-2ch`

> If `BlackHole 2ch` does not appear immediately after installing, run `sudo killall coreaudiod` in Terminal (`launchctl kickstart` is blocked when SIP is enabled) or reboot.

## Build & Run

```bash
chmod +x build.sh
./build.sh
open ~/Applications/BleepMic.app
```

macOS will prompt for Microphone permission the first time you start routing.

## Usage

1. Click the menu-bar icon and verify device selection:
   - **Input (Physical Mic)**: Your real mic (use a built-in or external mic — avoid Bluetooth headsets to prevent switching to HFP).
   - **Virtual Output (for voice app)**: `BlackHole 2ch`
   - **Monitor Output (headphones/speakers)**: Your headphones or speakers.
2. Click **Start Routing** (`啟動路由`).
3. In your voice app (e.g., Discord → Voice & Video):
   - **Input Device**: `BlackHole 2ch`
   - **Output Device**: Your normal headphones or speakers.
4. Hold **`⌥⌘B`** to bleep and release to unmute your mic.

> Note: The menu-bar UI strings are currently in Traditional Chinese.

## Troubleshooting

- **Bleep tone gets suppressed in Discord**: AI noise suppression (e.g., Krisp) can attenuate steady tones. Switch noise suppression to Standard or None if needed.
- **No audio or crackling**: Match the sample rate of your physical mic and `BlackHole 2ch` in Audio MIDI Setup (e.g., set `BlackHole 2ch` to `44,100 Hz`).
- **Bluetooth headphones suddenly sound muffled (HFP)**: Make sure neither macOS **System Settings → Sound → Input** nor BleepMic's physical mic is set to your Bluetooth headset.

## License

[MIT License](LICENSE)
