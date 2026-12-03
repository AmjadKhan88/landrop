# LanDrop - Offline Local Network File Transfer

LanDrop is a lightweight offline file-transfer app for **Windows 11** and **Android 13/14+**. It works over an Android Mobile Hotspot or a local Wi-Fi network with no internet connection.

## Download ready-made builds

Every push to `main` starts a GitHub Actions build that produces:

| Platform | File | How to get it |
| --- | --- | --- |
| Android | `LanDrop-Android.apk` | Open the latest workflow run under **Actions** and download the `LanDrop-Android-APK` artifact |
| Windows 11 | `LanDrop-Windows-x64.zip` | Open the latest workflow run under **Actions** and download the `LanDrop-Windows-EXE` artifact |

Tagged releases (`v1.0.0`, `v1.1.0`, ...) are also published under **Releases** with both files attached.

**Latest release:** <https://github.com/AmjadKhan88/landrop/releases/latest>

### Install the Android APK

1. Download `LanDrop-Android.apk` to your phone.
2. Open it and allow "Install unknown apps" for your file manager or browser if Android asks.
3. The APK is release-built and debug-signed, so it can be sideloaded directly. It is not signed for the Google Play Store.

### Run the Windows build

1. Extract the whole `LanDrop-Windows-x64.zip` to a folder.
2. Run `landrop.exe`.
3. Allow LanDrop through Windows Defender Firewall when prompted.
4. If device discovery does not work, run `allow-firewall.ps1` as Administrator. It opens UDP `45454` (discovery) and TCP `45455` (file transfer).

## How it works

- `lib/discovery_service.dart` - UDP broadcast discovery on port `45454`, including directed subnet broadcasts, peer expiration, and local IP scoring.
- `lib/network_service.dart` - TCP server/client on port `45455` with a `LFT1` framed header, 64 KB streaming chunks, TCP backpressure, periodic 2 MB disk flush backpressure, speed/ETA calculation, and direct saving to Downloads.
- `lib/main.dart` - Material 3 light/dark UI with editable device name, local IP display, Send File / Receive Mode actions, transfer progress, nearby peers, manual IPv4 fallback, and session history.
- `android/app/src/main/AndroidManifest.xml` - Android 13/14+ permissions for local network discovery and storage.

## Automated cloud build

The repository contains `.github/workflows/build.yml`. It uses Flutter `3.50.1` and runs on GitHub-hosted runners:

- **Android job**: Ubuntu + Java 17 + Flutter, builds `app-release.apk`.
- **Windows job**: Windows Server + Flutter + Visual Studio C++ tools, builds the portable Windows bundle.
- **Release job**: runs when a `v*` tag is pushed and attaches both files to a GitHub Release.

The repository contains the app source and the custom Android manifest, but not the generated Flutter platform folders. The workflow creates those automatically with `flutter create` before building.

## Build locally (optional)

You need the Flutter SDK installed.

### Android

```bash
./build_android.sh
```

Or manually:

```bash
flutter create --platforms=android --project-name=landrop .
flutter pub get
flutter build apk --release
```

APK output: `build/app/outputs/flutter-apk/app-release.apk`

### Windows 11

Run PowerShell:

```powershell
.\build_windows.ps1
```

Or manually:

```powershell
flutter create --platforms=windows --project-name=landrop .
flutter pub get
flutter build windows --release
```

Output folder: `build\windows\x64\runner\Release\`

## Windows firewall rules

Run these commands in an Administrator PowerShell window:

```powershell
New-NetFirewallRule -DisplayName "LanDrop TCP" -Direction Inbound -Protocol TCP -LocalPort 45455 -Action Allow
New-NetFirewallRule -DisplayName "LanDrop UDP" -Direction Inbound -Protocol UDP -LocalPort 45454 -Action Allow
```

## Project layout

```text
lib/                         Flutter application source
android/                     Custom Android manifest and generated project files
packaging/                   Windows helper files included in the ZIP
test/                        Unit and widget tests
.github/workflows/build.yml  GitHub Actions build and release workflow
build_android.sh             Local Android build helper
build_windows.ps1            Local Windows build helper
```
