# DigitalTouchBar

A software Touch Bar for MacBooks without one. A glass capsule that slides up from the bottom
edge of the screen when your cursor touches it, and hides again when you leave.

- Siri, Claude, AirDrop (one-tap on/off), Mission Control, Screenshot, Lock
- Drag sliders for brightness and volume, with haptic ticks
- Now playing with album art (Spotify, Apple Music, YouTube tabs); tap it to jump to the source
- Battery level drawn inside the battery icon
- Accent colour only lights up things that are on, like Control Center
- Hides in fullscreen apps; launches at login
- Everything is configurable from a JSON file, no rebuild needed

Needs macOS 13+ and the Xcode Command Line Tools (`xcode-select --install`).

## Install

```
git clone https://github.com/<your-username>/DigitalTouchBar.git
cd DigitalTouchBar
bash install.sh
```

Then allow it in System Settings > Privacy & Security > Accessibility, and allow the
Automation prompts for Spotify / Music / your browser.

Rebuilding changes the app's signature, so macOS may ask for Accessibility again after an update.

## Configure

Menu bar icon > **Edit Config...** opens
`~/Library/Application Support/DigitalTouchBar/config.json`. Saving reloads the bar.
The `_help` section in that file lists every option (button actions, `accentColor`,
`airdropMode`, `hideDelay`, ...).

## Notes

- Brightness, Bluetooth and AirDrop use macOS private APIs / preferences, so they may break
  on future macOS versions.
- Built with Swift Package Manager, SwiftUI and AppKit. Liquid Glass is used on macOS 26+,
  a frosted material before that.
