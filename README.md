# Retroid ROM Drop

<p align="center">
  <img src="Resources/icon_preview.png" width="128" height="128" alt="Retroid ROM Drop Icon" />
</p>

A lightweight, native macOS SwiftUI app for copying ROMs to Android gaming handhelds (Retroid Pocket 4/5/Mini, Odin 2, Anbernic Android, etc.) over **USB or Wi-Fi ADB** — without dragging macOS `._*` and `.DS_Store` junk onto your exFAT SD card.

> On a 1 TB exFAT SD card formatted with 512 KB blocks, every tiny 4 KB `._*` file created by macOS Finder wastes **0.5 MB** of disk space and slows down frontends like ES-DE. Retroid ROM Drop skips them automatically during transfer and includes a one-click cleaner for existing folders.

## Features

- **USB & Wi-Fi ADB:** Auto-discovers connected USB devices and Wireless Debugging mDNS services (`adb mdns services`). Remembers your last connected IP:port.
- **Built-in Wi-Fi Pairing:** Pair new Android 11+ devices over Wireless Debugging with the 6-digit pairing code — no terminal required.
- **Auto SD Card Detection:** Automatically finds the mounted external microSD card under `/storage/` and detects `ROMs` / `ROMS` plus live free/total space.
- **Drag-and-Drop Queue:** Drop ROM files or entire folders with auto-detection by file extension (`.gba`, `.gbc`, `.gb`, `.sfc`/`.smc`, `.nes`, `.n64`/`.z64`/`.v64`, `.nds`, `.rvz`, `.cso`, `.pbp`, `.cdi`, `.md`, `.nsp`, etc.) plus manual system and optional subfolder override (e.g., `psx/ps1`, `mame/mame2003`).
- **Live Progress & Cancel:** Streams per-file `adb push -p` progress, keeps a collapsible log drawer, and lets you cancel mid-transfer.
- **macOS Junk Prevention & Cleanup:** Automatically skips `._*` / `.DS_Store` files on transfer and provides a **Clean `._*`** button for existing SD card folders.
- **Quick Launch ES-DE:** One-click button to open ES-DE (`org.es_de.frontend`) on the device after copying ROMs.

## Requirements

- macOS 13.0+ (Apple Silicon `arm64`)
- `adb` installed via Homebrew:
  ```bash
  brew install android-platform-tools
  ```
- On your handheld: **Developer options → USB debugging** (and optionally **Wireless debugging** for cable-free transfers).

## Installation

### macOS (Apple Silicon)
1. Download **`RetroidROMDrop-1.1.5-arm64.dmg`** from the [Releases](https://github.com/typerod/retroid-rom-drop/releases) page.
2. Open the `.dmg` and drag **Retroid ROM Drop** into **Applications**.
3. On first launch (since the app is ad-hoc signed, not Apple-notarized), right-click **Retroid ROM Drop** → **Open** (or allow it in **System Settings → Privacy & Security**).

### Windows (x64)
1. Install Android Platform Tools (`adb.exe`) and make sure it's on your `PATH` (e.g., `winget install Google.PlatformTools`).
2. Download **`RetroidROMDrop-Windows-x64.exe`** from the [Releases](https://github.com/typerod/retroid-rom-drop/releases) page (built automatically by GitHub Actions from [`windows/`](windows/)).
3. Run it directly — no installer or Python needed.

*(To build the Windows `.exe` locally on Windows, run `windows\build-exe.bat`.)*

## Building from Source

No Xcode project required — builds directly with Swift Command Line Tools:

```bash
./build.sh
./package-dmg.sh
```

Output:
- App bundle: `build/RetroidROMDrop.app`
- Installer DMG: `build/RetroidROMDrop-1.1.5-arm64.dmg`

## License

[MIT](LICENSE)
