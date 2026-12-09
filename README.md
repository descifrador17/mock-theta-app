# Mock THETA

A Mac app that pretends to be a RICOH THETA 360° camera on Wi-Fi, so you can test an iOS app or SDK
against camera conditions you can't easily force on a real camera: low battery, full storage, camera
errors, slow or failing responses, a live view that drops.

Your iPhone talks to it exactly like a THETA (Open Spherical Camera Web API at `192.168.1.1:80`), so
the iOS app needs no changes.

## Build and run

```bash
scripts/build-app.sh          # → build/MockTheta.app
open build/MockTheta.app
```

Requires macOS 14+ and Xcode (Swift 6). No third-party dependencies.

## Connect your iPhone

1. In the app: **Setup › Make this Mac 192.168.1.1** (asks for your admin password).
2. iPhone on the same Wi-Fi: Settings › Wi-Fi › ⓘ › Configure IP › **Manual**:
   IP `192.168.1.10`, Subnet `255.255.255.0`, Router `192.168.1.1`.
3. Check in Safari on the iPhone: `http://192.168.1.1/osc/info` shows the camera's JSON. Run your app.
4. When done: Configure IP back to **Automatic**, and **Setup › Remove** on the Mac.

If step 3 fails, your router probably isolates Wi-Fi clients. The Setup screen also describes a
Mac-hotspot alternative (not verified on macOS 26).

## What it does

- **Models:** THETA S, SC (Web API 2.0: sessions, `fileUri`, `camera.getImage`, `camera._getLivePreview`)
  and V, Z1, X, SC2 (Web API 2.1: `fileUrl`, `camera.getLivePreview`, `camera.listFiles`).
- **Captures** are real 360° equirectangular JPEGs (GPano metadata, EXIF Make/Model) with a stamp
  showing the capture number, time and HDR. Drop your own 360 photos on the Capture screen to use them instead.
- **Live view** is an MJPEG stream of the scene slowly turning, with a clock so freezes are obvious.
- **Test controls** (all live, all persisted): camera on/off, battery level and state, refuse capture
  below N%, total/remaining storage, pictures-left override, pre-existing files, `_cameraError` values,
  response delay, random failure rate, force any command to fail with any OSC error, never answer a
  command, cut downloads halfway, THETA S session timeout, camera busy, capture/HDR durations,
  live-view fps / stop-after / freeze, Bluetooth advertising.
- **Presets:** Normal, Low battery, Dead camera, Storage almost full, Storage full, Overheating,
  Slow camera, Flaky, Live view drops.
- **Log** of every request with the response; requests Ricoh doesn't document for the chosen model
  are answered but flagged ⚠.
- **Bluetooth:** advertises with the serial as its name and the THETA service UUID, so it shows up as
  a THETA in scans. Advertising only, no Bluetooth commands.

Storage-full, battery-too-low and blocking camera errors make `camera.takePicture` fail with
HTTP 503 `serviceUnavailable` ("Storage full", "Battery too low", "Camera error: …"). Ricoh doesn't
document the real camera's error for these.

## Without an iPhone

```bash
swift run mocktheta-server --model s            # headless, port 8765 (--port, --model, --root)
scripts/smoke.sh http://127.0.0.1:8765          # walks the SDK flow: info → session → state → storage
                                                # → HDR capture → download → live view → delete → close
scripts/smoke.sh http://127.0.0.1               # same, against the running app
swift test                                      # unit + server tests
```

Files live in `~/Library/Application Support/MockTheta/`.

## Not included

Bluetooth commands (GATT), video recording, interval shooting, plugins, firmware update, Wi-Fi
client mode with digest auth.
