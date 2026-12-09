# Mock THETA

A Mac app that pretends to be a RICOH THETA 360° camera on Wi-Fi, so you can test an iOS app or SDK
against camera conditions you can't easily force on a real camera: low battery, full storage, camera
errors, slow or failing responses, a live view that drops.

Your iPhone talks to it exactly like a THETA (Open Spherical Camera Web API at `192.168.1.1:80`), so
the iOS app needs no changes.

![Mock THETA main window: camera switch, model, server status and one-click test presets](screenshots/main.png)

## Prerequisites

| You need | Why | Check |
|---|---|---|
| A Mac on macOS 14 (Sonoma) or later | the app's minimum | `sw_vers -productVersion` |
| Xcode 16 or later (Swift 6), opened once to accept its licence | builds the app and runs the tests | `swift --version` shows 6.x |
| The Mac's Wi-Fi on and joined to the same network as the iPhone | the iPhone reaches the Mac over Wi-Fi | |
| A network that is **not** itself 192.168.1.x | the Mac adds 192.168.1.1 as an extra address | `ipconfig getifaddr en0` doesn't start with `192.168.1.` |
| Nothing else on the Mac using port 80 | the mock camera serves on port 80, like a real THETA | `sudo lsof -iTCP:80 -sTCP:LISTEN` prints nothing |
| An admin password for the Mac | adding the 192.168.1.1 address | |
| An iPhone with the app you're testing | | |

What the scripts use:

- `scripts/build-app.sh`: `bash`, `swift`, `codesign`. All come with macOS and Xcode.
- `scripts/smoke.sh`: `bash`, `curl`, `xxd`, `jq`. All built into macOS 15+; on macOS 14 install jq
  with `brew install jq`.

If `swift --version` fails or shows Swift 5 although Xcode 16+ is installed, point the tools at it:
`sudo xcode-select -s /Applications/Xcode.app`. There are no third-party Swift packages to fetch.

## Run it, end to end

### 1. Build

```bash
git clone https://github.com/descifrador17/mock-theta-app.git
cd mock-theta-app
swift test                    # optional: runs the unit and server tests
scripts/build-app.sh          # → build/MockTheta.app
```

### 2. Launch

```bash
open build/MockTheta.app      # or drag it to /Applications first
```

On first launch macOS may ask about:

- **Bluetooth:** allow it if you want the Mac to show up as a THETA in Bluetooth scans. Denying is fine.
- **Incoming network connections** (only if the macOS firewall is on): click **Allow**, or the iPhone
  can't connect. A rebuilt app may ask again.

The header should show a green **Serving …**. If it shows "Can't listen on port 80", see
Troubleshooting.

### 3. Check it from the Mac

```bash
curl http://127.0.0.1/osc/info          # the camera's JSON
scripts/smoke.sh http://127.0.0.1       # SMOKE OK RICOH THETA Z1 (…)
```

### 4. Give the Mac the camera's address

In the app, click **Setup › Make this Mac 192.168.1.1** and enter your admin password. The header
shows **192.168.1.1 ready**. The address stays until you click **Remove**, reboot, or the Mac joins
another network. Check with `curl http://192.168.1.1/osc/info`.

### 5. Point the iPhone at it

On the iPhone: Settings › Wi-Fi › ⓘ next to the same network › Configure IP › **Manual**:
IP Address `192.168.1.10`, Subnet Mask `255.255.255.0`, Router `192.168.1.1`. Save.

While it's set like this the iPhone has no internet over Wi-Fi, just like on a real THETA's Wi-Fi.

### 6. Check from the iPhone

Open `http://192.168.1.1/osc/info` in Safari. You should see the camera's JSON, and the request
appears in the app's **Log**.

### 7. Test your app

- Pick the model under **Camera**. THETA S and SC use sessions; V, Z1, X and SC2 don't.
- Run your app's flow: connect → live view → capture → download → delete.
- Click a preset in the header (Low battery, Storage full, …) or change any control. Changes apply
  immediately; nothing needs restarting.
- Watch **Log** for every request and response. ⚠ marks requests Ricoh doesn't document for the
  chosen model.

### 8. Clean up

- iPhone: set Configure IP back to **Automatic**.
- Mac: click **Setup › Remove** (rebooting also removes the address).

### Troubleshooting

- **"Can't listen on port 80":** another program has the port. Find it with
  `sudo lsof -iTCP:80 -sTCP:LISTEN`, quit it (the built-in Apache: `sudo apachectl stop`), then
  click **Setup › Retry**.
- **Safari on the iPhone can't open 192.168.1.1:** check that both header dots are green, the iPhone
  is on the same Wi-Fi as the Mac, and the firewall allows MockTheta (System Settings › Network ›
  Firewall › Options). Guest and office networks often stop devices from talking to each other; try
  another network, or the Mac-hotspot alternative on the Setup screen (not verified on macOS 26).
- **Your network already uses 192.168.1.x:** the Mac's extra address would clash with your router.
  Use another network or the Mac-hotspot alternative.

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

## Screenshots

| | |
|---|---|
| ![Faults pane: response delay, random failures, force a command to fail, never answer, cut downloads, session timeout, camera busy](screenshots/faults.png) | ![Files pane: captured 360° images with thumbnails](screenshots/files.png) |
| **Faults:** delays, random failures, force any command to fail or hang | **Files:** what's on the "camera", with delete and Reveal in Finder |
| ![Log pane: every request with status and timing; a request not documented for the Z1 is flagged](screenshots/log.png) | ![Setup pane: server status, the 192.168.1.1 button and iPhone steps](screenshots/setup.png) |
| **Log:** every request and response; ⚠ marks requests the chosen model doesn't document | **Setup:** server status, the 192.168.1.1 button and the iPhone steps |

A capture as your app receives it, a 360° equirectangular image (shown smaller here):

![A captured 360° equirectangular test image stamped MOCK THETA, capture number, time and HDR](screenshots/capture.jpg)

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
