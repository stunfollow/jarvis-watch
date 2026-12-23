# jarvis-watch

JARVIS watch edition (Huawei WATCH 6 / HarmonyOS 7.0, ArkTS Stage, API 26). The watch acts as a **thin client**: it handles the glanceable UI, expression animations, microphone capture, and Wear Engine P2P communication; ASR / TTS / model inference and the Hub connection are handled by the phone-side [jarvis-phone](https://github.com/stunfollow/jarvis-phone).

Related repositories: [jarvis-phone](https://github.com/stunfollow/jarvis-phone) (phone app) · [jarvis-backend](https://github.com/stunfollow/jarvis-backend) (desktop / server-side Hub gateway) · [Jarvis-mac](https://github.com/stunfollow/Jarvis-mac) (macOS desktop edition)

- bundleName: `com.ronnie.jarviswatch`
- Current version: 0.1.0
- Form factor: wearable app (466×466 round screen), plus a home screen service widget

## Features

- **Expression main screen**: eyes and mouth on a pure black background, switching between idle/listening/thinking/speaking/error expressions and blinking animation with state
- **Voice interaction**: tap the face to toggle continuous conversation; the watch microphone captures 16k mono PCM and sends it in real time over P2P to the phone for streaming ASR; the phone speaks via TTS and echoes text
- **Connection and sync**: Wear Engine P2P connects to the phone bridge service, syncing the current Agent, topic, recent messages, and streaming replies; auto-reconnects on disconnect
- **ESC and commands**: tap the text area to send ESC (single/double tap); voice commands share the same parser as the phone (new topic, topic list, rename, compress, etc.)
- **Agent selection**: tap the top Agent row to enter the selection page; turn the crown to scroll through the phone's pinned Agents
- **Service widget**: 2×3 widget shows Agent name, expression, status, and latest reply; tapping opens the app

Full requirements and interaction details are in [SPEC.md](SPEC.md), and the machine-readable summary is in [SPEC.json](SPEC.json).

## Architecture

```
Watch app (this repo)
  ├─ Expression/text UI and state machine
  ├─ Watch microphone AudioCapturer
  └─ Wear Engine P2P client
        ⇅ Messages (≤4KB, audio chunks + JSON events)
Phone-side jarvis-phone · WatchBridge (P2P server)
  ├─ Watch audio → ASR (local or cloud) → Agent → TTS
  └─ Status/recognition/replies pushed back to watch in real time
        ⇅
Phone-local Agent / remote Hub (see also jarvis-backend)
```

## Preparation and build

Environment requirements:

- DevEco Studio or HarmonyOS command-line tools (API 26 SDK, hvigor, Node, JAVA_HOME)
- WATCH 6 with developer mode enabled; real-device debugging requires registering the debug device on AGC and applying for Wear Engine capabilities

Signing (**do not commit to the repository**):

1. Open `src/` with DevEco Studio and configure independent auto/debug signing for `com.ronnie.jarviswatch` (do not reuse jarvis-phone's certificate)
2. Run `node tools/signing.mjs extract` to generate `signing.local.json` in the project root (gitignored)
3. `./build.sh` injects signing temporarily and automatically restores `src/build-profile.json5` afterward

```bash
./build.sh                         # build debug HAP
WATCH_SERIAL=<hdc target> ./build.sh install   # install to watch
```

Artifact: `src/entry/build/default/outputs/default/entry-default-signed.hap`

### Wear Engine peer identifiers (pairing only)

The two constants in `WatchBridge.ets` are the signing profile's `app-identifier` (not the APP ID string from the AGC console):

- `PHONE_APP_ID`: the `app-identifier` of the phone `jarvis-phone` signing profile (placeholder in the repo)
- `WATCH_APP_ID`: the `app-identifier` of the watch `jarvis-watch` signing profile (placeholder in the repo)

For local builds, create `wear.local.json` in the project root (gitignored):

```json
{ "phoneAppId": "<phone signing profile app-identifier>", "watchAppId": "<watch signing profile app-identifier>" }
```

`./build.sh` injects it temporarily and restores it after the build; you can also replace the two placeholders manually as prompted.

The phone-side `jarvis-phone` `module.json5` must fill in the AGC Client ID, and the `WATCH_APP_ID` in its `WatchBridge.ets` corresponds to the `app-identifier` of the watch signing profile; pairing also requires: the phone and watch apps come from the same AGC project, Wear Engine permission has been granted, the AGC app has a signing certificate SHA256 fingerprint configured, and the app-identifier matches in the HC-side profile.

> Note: Wear Engine capabilities require Huawei review, usually **1–2 weeks**; submission requires a description of use, UI screenshots, and the authorization path (see [SPEC.md](SPEC.md)). It is recommended to install `jarvis-phone` on the phone and get it working first, then add the watch.

## License

MIT, see [LICENSE](LICENSE).
