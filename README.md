# Performance and Energy Lab

A Flutter teaching app for comparing a naive mobile client with a more efficient client. Both modes display the same 60 generated items and let you like items, while a local Node.js server measures requests and bytes sent. Switch modes and compare the counters to see how choices such as pagination, compression, image sizing, and batching affect network use.

## What the lab demonstrates

The app has two modes:

| Technique | Naive | Optimized |
|---|---|---|
| Item fields | Fetches every field, including a long description | Requests only `id`, `title`, and `category` |
| List loading | Fetches all 60 items in one request | Fetches 10 items at a time while you scroll |
| JSON transfer | Requests uncompressed JSON | Accepts gzip-compressed JSON |
| Images | Requests 400 x 400 images for 64 x 64 display slots | Requests 64 x 64 thumbnails |
| Likes | Sends one request for each tap | Sends up to five likes together, or flushes after five seconds |

The optimized mode also sends any queued likes when the app goes into the background or when you switch modes. The server's **Refresh stats** display reports request counts and bytes actually sent, including the separate item, image, and like totals. Use **Reset** to clear the server counters before a comparison.

## Prerequisites

| Tool | Version |
|---|---|
| Flutter | 3.x stable, with Android support configured |
| Dart | Bundled with Flutter |
| Node.js | 18 or newer |
| Android SDK | Platform tools, emulator, Android platform, and a system image |

Android Studio is optional. On Windows, hardware acceleration through WHPX or Hyper-V should be available for a usable emulator.

## One-time Android emulator setup

Skip this section if you already have an Android Virtual Device (AVD). In PowerShell, configure the SDK tools (adjust the SDK directory if yours differs):

```powershell
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\sdk"
$env:PATH = "$env:ANDROID_HOME\cmdline-tools\latest\bin;$env:ANDROID_HOME\platform-tools;$env:ANDROID_HOME\emulator;$env:PATH"
```

Install the SDK packages, accept Flutter's Android licenses, and create an AVD:

```powershell
sdkmanager "platform-tools" "emulator" `
  "platforms;android-34" `
  "system-images;android-34;google_apis;x86_64"

flutter doctor --android-licenses

avdmanager create avd -n lab_avd `
  -k "system-images;android-34;google_apis;x86_64" `
  -d pixel_6
```

## Run the app on Windows

Use three PowerShell terminals, all under the same Windows account.

### 1. Start the lab server

From the project directory, run:

```powershell
node server/server.js
```

Keep this terminal open. The server listens on port `8080` and prints each request and the response size. The Android emulator reaches the host computer using `10.0.2.2`, which is the app's default server address.

### 2. Start the Android emulator

In another terminal, run:

```powershell
$sdk = "$env:LOCALAPPDATA\Android\sdk"
& "$sdk\emulator\emulator.exe" -avd lab_avd
```

Keep the emulator running and wait for Android to finish booting. In a terminal, confirm ADB sees it as `device`:

```powershell
& "$sdk\platform-tools\adb.exe" devices
```

The expected entry looks like `emulator-5554    device`. The emulator name/serial may differ on another machine.

### 3. Build, install, and launch the Flutter app

In a third terminal, from the project directory, run:

```powershell
flutter devices
flutter run -d emulator-5554
```

Use the serial shown by `adb devices` if it is not `emulator-5554`. `flutter run` builds a debug APK, installs it on the selected emulator, and starts the app. Leave this terminal open to see build and app logs. Press `r` in this terminal for hot reload or `q` to stop the Flutter run session.

The first Android build can take several minutes and use noticeable CPU, memory, and disk activity while Gradle downloads and compiles dependencies. Later builds are generally faster because Gradle and Flutter reuse cached outputs. Java messages about restricted native methods from Gradle may be warnings only; the build is successful if it proceeds to `Built ...app-debug.apk` and installs the app.

## Run on a physical Android phone

Enable Developer options and USB debugging on the phone, connect it, and confirm it appears in `flutter devices`. A phone cannot use the emulator-only `10.0.2.2` host address. Use the computer's LAN IP as the server address:

```powershell
flutter run -d <phone-device-id> --dart-define=SERVER_URL=http://<PC-LAN-IP>:8080
```

Keep the phone and computer on the same network and allow the phone to reach port `8080` through the computer's firewall if prompted.

## Troubleshooting the Android run

### `No supported devices connected`

Check that the emulator has completed booting and appears as `device` in `adb devices`. Flutter lists only devices it can use; a device marked `offline` is not ready. Then run `flutter devices` and start the app with the exact ID shown by ADB:

```powershell
flutter run -d emulator-5554
```

### Emulator shows `offline`

Restart ADB and check the status again:

```powershell
$sdk = "$env:LOCALAPPDATA\Android\sdk"
& "$sdk\platform-tools\adb.exe" kill-server
& "$sdk\platform-tools\adb.exe" start-server
& "$sdk\platform-tools\adb.exe" devices
```

If it remains offline, close the emulator, stop any leftover emulator processes, and launch the AVD again. Run the emulator and Flutter from the same Windows account/session so they use the same Android user files:

```powershell
Get-Process emulator, qemu-system-x86_64 -ErrorAction SilentlyContinue | Stop-Process -Force
& "$sdk\emulator\emulator.exe" -avd lab_avd
```

Wait for Android to boot, then verify `adb devices` reports `device` before running Flutter. `Stop-Process` closes emulator processes; unsaved state in the virtual device may be lost.

### `Running Gradle task 'assembleDebug'...`

This is the Android build step. The first build can take a while, especially while Gradle downloads dependencies. Let it continue if the output is still progressing. If it fails, use the final error text after the Gradle task to diagnose the specific problem; the line by itself is not an error.

## Compare the modes

1. Start the server and app as described above.
2. Select **Naive**, tap **Reset**, then tap **Load items**. Like several items and tap **Refresh stats**.
3. Note the request counts and data sent. The server terminal also logs response sizes.
4. Select **Optimized**, tap **Reset**, and load the items. Scroll to load later pages, like several items, and wait up to five seconds (or like five items) for queued likes to flush. Tap **Refresh stats** again.
5. Compare the item requests, image requests, like requests, and total bytes between modes.

The generated data is deterministic, so the same item content and images are used each time. Image requests can be served from Flutter's cache after the first load; tap **Reset** resets server counters but does not clear the app's image cache. For a fair image-byte comparison, restart the app between runs or compare the first load of each mode.

## Server endpoints

The Node.js server uses built-in modules only; no `npm install` is needed.

| Endpoint | Purpose |
|---|---|
| `GET /items` | Return items; optional `fields`, `offset`, and `limit` parameters |
| `GET /image/:id?size=64` | Generate and return an item image at the requested size |
| `POST /like` | Record one or more item likes, with JSON such as `{"ids":[1,2,3]}` |
| `GET /stats` | Read request and byte counters; this read is not counted |
| `POST /reset` | Reset the counters; this request is not counted |

You can inspect the local server in a browser at `http://localhost:8080/stats` while it is running.

## Project structure

```text
simulator_app/
|-- lib/main.dart                 Flutter UI and naive/optimized client logic
|-- server/server.js              Local generated-data API and traffic counters
|-- android/app/src/main/         Android app configuration
|-- pubspec.yaml                  Flutter dependencies
`-- README.md                     Setup and lab instructions
```
