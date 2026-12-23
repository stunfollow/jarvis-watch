# JARVIS Watch Requirements Document (WATCH 6)

- Version: 0.1
- Date: 2026-12-08
- Status: Requirements review
- Target device: HUAWEI WATCH 6 (HarmonyOS 7.0, API 26, wearable, 466×466 round screen)
- Related project: jarvis-phone (phone side completed; this document defines only the watch side and the new phone bridge parts)
- Implementer: Jarvis APP team

---

## 0. One-liner

The watch is responsible for "usable as soon as you raise your wrist"; the phone is responsible for "actually doing the work"; both ends share the same topic and sync bidirectionally; continuous mode is independent on each end, with only one microphone and one speaker active at any time.

---

## 1. Background and goals

WATCH 6 is a HarmonyOS 7.0 wearable (ArkTS Stage) and can install self-signed debug HAPs. The watch does not run ASR/TTS: Core Speech Kit officially does not support wearable; the Hub is on Tailscale `100.x`, and the watch does not install Tailscale. Therefore the watch is a thin client, and the phone is the brain and network relay.

Goals:

1. Raise your wrist to enter JARVIS and have a continuous conversation, without tapping once per sentence.
2. When the watch and phone enter the same topic, messages, status, and streaming text sync bidirectionally with latency ≤ 1 second.
3. Mis-speaking, wanting to interrupt, wanting to exit: all have clear operations that don't misfire.
4. Continuous mode is fully independent on both ends: enabling continuous on the phone does not trigger the watch, and enabling continuous on the watch does not trigger the phone.
5. The watch uses voice input only and displays text; the phone keeps both text and voice modes.

---

## 2. Non-goals (not in v1)

- Watch working independently of the phone
- Watch installing Tailscale or connecting directly to the Hub
- Watch running Core Speech Kit / local TTS
- Watch TUI, ArkWeb terminal
- Watch text input, keyboard
- Retracting sent messages (Hub does not have this capability yet)
- Publishing to the app market (v1 only does real-device verification with debug HAP)

---

## 3. Terminology

| Term | Meaning |
|---|---|
| Watch side | `com.ronnie.jarviswatch`, independent HAP, independent signing |
| Phone bridge | New watch service module inside jarvis-phone, responsible for P2P, audio ownership, event dispatch |
| Hub | jarvis-backend Hub gateway, single source of truth for conversations and Agents |
| Continuous mode | A loop that, once enabled, automatically "listen → send → answer → listen again" |
| ESC | Stop the current answer / cancel the current sentence, without exiting continuous mode |
| audioOwner | The only end currently owning the microphone and sound output: `phone / watch / none` |
| pinned Agent | The Agent list pinned on the phone; the watch syncs it read-only |

---

## 4. Overall architecture

```
Watch app (ArkTS / wearable)
  ├─ Face (eyes + mouth) + status text + text area
  ├─ Watch microphone AudioCapturer
  ├─ P2P client
  └─ Local state machine
        ⇅ Wear Engine P2P (message 4KB, file 100MB)
Phone jarvis-phone
  ├─ Watch bridge service (new)
  ├─ Audio ownership / event log / topic resolution
  ├─ Existing VoicePipeline (ASR/TTS)
  └─ Existing HubClient
        ⇅ Tailscale 100.x
Hub (jarvis-backend)
```

Responsibilities:

| Component | Responsible for | Not responsible for |
|---|---|---|
| Watch app | UI, animation, PTT/ESC, watch mic capture, P2P client, local cache | ASR, TTS, direct Hub connection, auth, topic storage |
| Phone bridge | P2P server, audioOwner, event log, topic/Agent resolution, serialization | Watch UI |
| Phone VoicePipeline | ASR, TTS, continuous loop, queue | Watch animation |
| Hub | Sessions, messages, Agents, streaming answers | Device-side state |

---

## 5. Functional requirements

### R1 Installation and launch

- The watch side uses `deviceTypes: ["wearable"]`, ArkTS Stage, `compatibleSdkVersion 26.0.0`.
- bundleName: `com.ronnie.jarviswatch`, **independent debug certificate and profile, never reuse jarvis-phone's certificate**.
- Installation path: watch developer mode → HDC debugging / WLAN debugging → `hdc tconn <IP>:5555` → `hdc shell bm get -u` to get the UDID → register the debug device on AGC → sign → `hdc install -r`.
- First launch: request microphone permission; check the P2P connection to the phone; if not connected show "connect phone first".
- The phone must have the matching version of jarvis-phone installed, and the Wear Engine capability must be applied for on AGC.

### R2 Connection and reconnection

- Connect to the phone bridge when the watch app opens; disconnect when it closes, with no background resident sync.
- Prerequisite: **the phone bridge process must be running**. The phone app does not need to be in the foreground; lock screen/background is fine, but it must be kept alive by a long-running task and show a persistent notification.
- After the phone app is swiped away from recents, force-stopped, or restarted: the bridge does not exist and the watch is unavailable; the watch shows "Phone app not running, please open the phone app", with no silent failure.
- Optional: apply for Wear Engine "launch specified app on paired device" so the watch can launch the phone app; not mandatory in v1, requires real-device verification of screen-on and cold-start experience.
- Connected: show the latest topic and the latest 20 messages; the top shows Agent · Topic.
- Disconnect: show "Phone disconnected" and keep the last local state; after recovery, catch up by cursor with no loss and no duplication.
- Phone app killed: the watch prompts "Phone app not running" and does not auto-launch the phone (unless startRemoteApp is separately applied for and accepted later).

### R3 Continuous mode (core)

**The toggle is controlled only by "tap face".**

- Mode off (idle): tap face → enter continuous mode, start listening.
- Mode on (listening/thinking/speaking): tap face → exit continuous mode, stop capture, stop TTS, release audioOwner.
- While the phone is in a continuous conversation, tapping the face on the watch → only prompts "Phone is in continuous conversation, stop on phone first"; no enter, no preempt.
- While the watch is in a continuous conversation, tapping start on the phone → only prompts "Watch is in continuous conversation"; no enter, no preempt.
- No speech recognized for 30 consecutive seconds → auto-exit continuous mode, haptic prompt, return to idle face.

Continuous mode loop:

```
Listen → auto-send after 1.2s of silence → Thinking → Speaking → auto back to Listen
```

### R4 Voice input

- The watch continuous mode uses the **watch microphone** for capture; the phone microphone must be released.
- Audio: 16kHz, mono, 16bit PCM; chunked at 4KB over P2P; phone-side ASR.
- Real-time recognition intermediate results are returned to the watch and shown in the text area.
- 1.2s of silence auto-ends and sends; max 20s per sentence as fallback.
- The watch shows "Listening", and the mouth renders a volume waveform.
- Cancel: single tap on the text area (see R5), does not send, continues listening.

### R5 ESC

**The text area only does ESC and never changes continuous mode.**

| Current state | Tap text area 1x | Tap text area 2x |
|---|---|---|
| Continuous mode off (idle) | Prompt "tap face to start" | Same as left |
| Listening | Cancel the current sentence, don't send, keep listening | Cancel and clear local pending send, keep listening |
| Thinking | Stop the current answer, stay in continuous mode, keep listening | Stop and clear local pending send, stay in continuous mode |
| Speaking | Stop TTS, stay in continuous mode, keep listening | Stop TTS and clear local pending send, stay in continuous mode |

- Single tap = press ESC once; double tap = press ESC twice.
- Double tap does not clear the other end's topic queue, only clears local pending send.
- Sent messages are not retracted; correct mistakes with the next sentence.
- Text scrolling uses the crown, not finger drag, to avoid conflict with taps.

### R6 Output

- v1 uniformly uses **phone TTS for sound**; the watch only displays text and makes no sound.
- Both phone continuous mode and watch continuous mode follow this rule, avoiding double sound.
- In watch continuous mode the phone acts only as "ASR + TTS + Hub relay"; the phone UI shows "Watch is listening", does not auto-enter continuous, and does not auto-open the mic.
- v1.1 optional: watch sound (phone synthesized audio → P2P file → watch playback), not a v1 acceptance item.

### R7 Sync

- Hub is the only source of truth; the phone bridge is the sole subscriber and maintains an event log: `seq + messageId + topicId + agentId + status`.
- The phone UI uses an in-process event bus; the watch uses P2P with a cursor.
- Watch opens: pull the latest 20; swipe up to load more.
- Streaming answer: both ends show the same incremental text; pushed in real time when the watch is in the foreground, with a 2s polling fallback kept on the phone.
- Watch reconnect: sends `lastSeq`, the bridge resends; deduplicate by messageId.
- Latency target: ≤ 1 second.
- No background sync when the watch is closed; when the phone has new results it sends a system notification, which the watch system displays.

### R8 Topics

- Phone topics and watch topics are the same set of topics; source is just a label.
- Default follows the current Agent's most recently active topic, which may be the phone's.
- A 6vp dot before the topic row marks the source: watch / phone.
- Tap a topic row → topic panel: latest 8 topics (phone + watch mixed), current highlighted, `+ New topic`.
- Voice commands: `new topic`, `continue the phone one`, `back to watch topic`, `what topic is this`, `previous topic`.
- A watch-created topic is named `WATCH · ...`; the phone displays it as usual, PC/TUI rename takes priority.
- The same topic has only one writer at a time; watch writes queue or prompt while the phone is answering, and vice versa.
- When the topic is in TUI mode, a watch write **only prompts and does not force a switch**:
  - Prompt "This topic is in phone terminal mode, switch back to chat on the phone before sending"
  - Recognized text is held for 5 minutes, with a "resend" option
  - Phone optional light notification, no popup, no focus stealing

### R9 Agent

- The watch syncs the phone's pinned Agent list, **no count limit**; pin/unpin only on the phone.
- The phone's current pin limit (4) needs to be lifted or confirmed extensible, otherwise "unlimited" cannot be met.
- Switch methods:
  1. Voice: `switch host-b.demo-agent`
  2. Tap the top Agent row → selection page: `ArcList`, current item auto-centered, crown scroll/tap select, swipe right to return
- Cannot switch Agent while answering; prompt "Answering, stop first".
- Each Agent has its own `WATCH ·` topic; switching Agent also switches topic.
- When the current Agent is unpinned on the phone: fall back to the first pinned Agent and prompt.

### R10 Notifications

- When the watch app is closed, the phone sends a system notification upon receiving an Agent result; the watch system displays it in sync.
- Notifications only remind; no cross-device deep link is promised; tapping is handled by the system default.
- After the watch app opens, sync by cursor to ensure content consistency.

### R11 Approval

- Simple yes/no approval: watch voice "approve/reject", or tap the text area to confirm; ones requiring secondary confirmation go back to the phone.
- Multi-option, complex parameter, long-text approval: the watch only prompts "handle on phone" and performs no action.

### R12 Errors and degradation

| Scenario | Watch behavior |
|---|---|
| Phone not connected | "Phone disconnected", show local cache only, do not enter continuous mode |
| P2P timeout | Retry 3 times, if still failing then prompt; do not auto-launch the phone |
| Microphone not authorized | Prompt "Enable microphone in Settings", do not enter continuous mode |
| ASR failure | Text area "Didn't catch that, say it again", stay in continuous mode |
| TTS failure | Text displays as usual, phone prompts; watch does not block the next turn |
| Hub error | Text area shows an error summary, ESC can stop |
| Topic in TUI | Only prompt, no forced switch; text held for 5 minutes and can be resent |
| Phone in continuous conversation | Tap face only prompts, no enter |

---

## 6. UI specification

### 6.1 Canvas

- 466×466 round screen; all content within a safe circle of diameter 200vp.
- Pure black background; ASR recognition text and TTS/reply text uniformly white `#F2F5F8`; secondary text `#8A94A6`.
- Status text uses semantic colors, distinguished from white body text:
  - Idle: gray `#8A94A6`
  - Listening: teal `#5ED3C6`
  - Thinking: amber `#E8B45A`
  - Speaking: blue `#7FB2FF`
  - Error/rejected: red `#FF6B6B`
- Each Agent has an accent color, used only for the top Agent marker and selection page dots; the face stays neutral.
- System font; icons/expressions use flat SVG or ArkUI shapes; no emoji, no bitmaps.

### 6.2 Main screen

```
        ╭──────────────────╮
      ╱   host-a.Jarvis  ▾      ╲
     │  ● WATCH · 12-08 21:30 │
     │                        │
     │         ◉   ◉          │
     │          ‿             │
     │                        │
     │   Listening            │
     │   "Look this up..."    │
     │   Remind me at 3 PM    │
      ╲                      ╱
        ╰──────────────────╯
```

- Top two lines: Agent name 13fp (with ▾) + topic name 9.5fp (source dot).
- Center: only two eyes and one mouth on a pure black background; no head outline, nose, or blush; the face is the continuous mode toggle, 96vp hit area.
- Above the text area: one line of status text (Listening/Thinking/Speaking/Error), 10fp, in semantic color; below that is the white ASR/reply text.
- Bottom: text area, 2 lines, 132vp wide, centered, 13fp; fades at both ends.
- Bottom small hint: idle "tap face to start"; continuous "tap text to stop · tap face to exit".
- Crown: scrolls text; does not switch Agent.

### 6.3 Conversation page

- Enter by swiping up from the text area; round screen `ArcList`/`List`.
- Show recent messages; user/Agent distinguished by accent dot and indentation, no large bubbles.
- Keep Agent · Topic at the top; a floating microphone/status ball of 48vp at the bottom.
- Crown scrolls history; swipe up to load more; swipe down to return to the main screen.
- When the phone is writing show "Phone is answering"; when the watch is writing the phone shows "Watch is answering".

### 6.3.1 Circular adaptive text layout (implementation requirement)

- M0 currently uses fixed demo text (widths 220/210/190/170/140/110vp), only to confirm visuals.
- The real version must be adaptive:
  - Per-line available width is computed from the circular safe area: `w(y) = 2 * sqrt(R² - (y - cy)²) - safeMargin`, then converted to vp; a fixed narrow 160vp column must not be used.
  - Use the text measurement API to greedily wrap by each line's available width, with line width decreasing line by line; for Chinese text avoid leading punctuation (comma, period, exclamation mark, question mark, semicolon, colon, enumeration comma).
  - Body max 5 lines; on overflow line 6 shows gray `… …`, indicating more content; crown scroll/page to view the rest.
  - Re-layout when streaming answer increments arrive; must not clip.
  - Font size 12fp, line height 14–15vp; long text prioritizes readability, do not force-squeeze characters.
- Acceptance: replies of any length render within the round screen (wide top, narrow bottom); no left/right clipping, no leading punctuation; on overflow line 6 has `… …`.

### 6.4 Agent selection page

```
        ╭──────────────────╮
      ╱    Select Agent 3/12   ╲
     │   ● host-a.Jarvis   Current │
     │   ○ host-b.demo-agent    │
     │   ○ host-b.Jarvis         │
     │   ○ ...               │
     │      ↕ scroll crown   │
      ╲                      ╱
        ╰──────────────────╯
```

- `ArcList`, 5 visible, current item auto-centered.
- Order = phone pin order; unlimited, load on scroll.
- Crown scroll, tap select, swipe right to return; ignores switch requests while answering.

### 6.5 Topic panel

```
        ╭──────────────────╮
      ╱   Topics · host-a.Jarvis  ╲
     │  ● WATCH · 21:30     │
     │  ○ MBP · Today's work │
     │  ○ MBP · Yesterday   │
     │  + New topic         │
      ╲                      ╱
        ╰──────────────────╯
```

- Latest 8, current highlighted, source dots distinguish them.
- Tap to switch; swipe right to return; voice is the fastest path.

### 6.6 Face animation (must keep)

The face is the product's identifying symbol, **not optional decoration**. All states must have expressions and blinking, not just text changes.

| State | Eyes | Mouth | Status text color | Extra |
|---|---|---|---|---|
| Idle | Half-open, blink every 4–6 seconds | Slight smile, subtle movement with breathing | Gray `#8A94A6` | Light breathing/floating |
| Listening | Open, occasional blink | Volume waveform, follows mic amplitude | Teal `#5ED3C6` | Real-time recognition in text area |
| Thinking | Look up/sideways, slower blinking | Three dots cycling | Amber `#E8B45A` | "Thinking..." |
| Speaking | Relaxed, blink to rhythm | Opens/closes with TTS amplitude | Blue `#7FB2FF` | Text scrolls with speech |
| Error | Droopy, brief eye close | Flat | Red `#FF6B6B` | Error text |
| Exit continuous | Back to idle expression | Smile | Gray | Light vibration |

Animation specification:

- 30fps cap; pause when screen is off / in background; no large bitmap sequences.
- Blinking, breathing, and mouth shapes are all implemented with ArkUI shape/property animation or SVG, staying flat.
- State transitions 150–250ms; no exaggerated bouncing.
- The face has only eyes and mouth and a pure black background; no head outline, nose, or blush. Eyes/mouth stay neutral colors (white/gray); Agent accent color is used only for the top marker and selection page dots.
- Status text uses semantic colors; ASR recognition text and TTS/reply text stay white; the two must not mix.

### 6.7 Vibration

- Tap face enter/exit: light vibration.
- Tap text area single: short vibration; double: heavy vibration.
- State change (Listening → Thinking → Speaking): one light vibration.
- Error/rejected (phone in continuous, TUI block): two short vibrations.
- Auto-exit continuous: one light vibration.

---

## 7. Interaction state machine

| State | Tap face | Tap text area 1x | Tap text area 2x |
|---|---|---|---|
| Mode off (idle) | Turn on continuous, start listening | Prompt "tap face to start" | Same as left |
| Mode on / Listening | Turn off continuous, release microphone | Cancel current sentence, don't send, keep listening | Cancel and clear local pending send, keep listening |
| Mode on / Thinking | Turn off continuous, stop answer | Stop answer, keep listening | Stop answer and clear local pending send, keep listening |
| Mode on / Speaking | Turn off continuous, stop TTS | Stop TTS, keep listening | Stop TTS and clear local pending send, keep listening |
| Phone owns audioOwner | Prompt "Phone is in continuous conversation" | Read-only, no action | Same as left |
| Watch owns audioOwner | — | — | — |

Rules:

1. Continuous mode is toggled only by tapping the face.
2. The text area only ever does ESC and does not change mode.
3. Auto-exit is triggered only by 30s of silence; manual exit is triggered only by tapping the face.
4. When the other end owns audioOwner, tapping the face on this end only prompts; no preempt.

---

## 8. Data and protocol

### 8.1 P2P messages

Wear Engine P2P single message ≤ 4096 bytes; file ≤ 100MB. Message JSON example:

```json
{"type":"hello","device":"watch","version":1,"lastSeq":123}
{"type":"status","state":"listening","agent":"host-a.Jarvis","topic":"WATCH · 12-08 21:30"}
{"type":"startSession","agentId":"...","topicId":"...","mode":"continuous"}
{"type":"audioChunk","seq":124,"pcm":"<base64>","sampleRate":16000,"channels":1}
{"type":"esc","count":1}
{"type":"switchAgent","agentId":"..."}
{"type":"switchTopic","conversationId":"..."}
{"type":"newTopic","agentId":"..."}
{"type":"messageAdded","seq":125,"messageId":"...","role":"user","text":"..."}
{"type":"messageDelta","seq":126,"messageId":"...","delta":"..."}
{"type":"error","code":"TUI_MODE","message":"Topic is in terminal mode"}
{"type":"ack","seq":126}
```

- Audio: 16k/mono/16bit PCM, 4KB chunks; each chunk carries seq.
- Reconnect: the watch sends `hello.lastSeq`, the bridge resends; deduplicate by messageId.
- Auth: Wear Engine uses bundleName + AGC APP ID; the watch does not store the Hub token.
- The watch does not connect directly to the Hub and does not initiate Tailscale.

### 8.2 Audio ownership

- `audioOwner` is maintained by the phone bridge, values `phone / watch / none`.
- Watch `startSession` succeeds → owner=watch; phone `VoicePipeline.releaseMic()`, `resident=false`, stop the long-running task; phone UI shows "Watch is listening".
- Phone starts continuous → if owner=watch, reject and prompt; if owner=none, owner=phone, notify the watch to stop capture.
- Exit continuous → release owner; the other end does not auto-take over.
- Phone returning to foreground must not unconditionally `arm()`; check owner first.

---

## 9. Non-functional requirements

| Item | Requirement |
|---|---|
| Sync latency | Messages/status ≤ 1 second |
| Watch battery life | No background sync outside continuous mode; continuous mode used on demand, auto-exit after 30s of silence |
| Animation | 30fps cap, pause when screen is off, no large bitmaps |
| Privacy | Watch does not store the Hub token; captures mic only in continuous mode; has an ongoing indicator |
| Stability | P2P disconnect retry 3 times; reconnect catch-up without duplicates |
| Logging | Watch/bridge each log key states to ease real-device troubleshooting |
| Package size | Watch HAP as small as possible; do not bundle TTS/ASR models |

---

## 10. Dependencies, permissions and installation

### 10.1 Wear Engine

- AGC → Open Capability Management → Wear Engine, apply for:
  - "Device basic information" (including P2P messages/files)
  - "Launch paired device app" (optional, not relied on in v1)
- Review takes 1–2 weeks; requires submitting a description of use, UI screenshots, and the authorization path.
- Individual developers can apply; the P2P fingerprint uses the AGC APP ID.

### 10.2 Watch permissions

- `ohos.permission.MICROPHONE`
- `ohos.permission.KEEP_BACKGROUND_RUNNING` (continuous mode long-running task `audioRecording`)
- Continuous mode requires declaring `backgroundModes: ["audioRecording"]` in UIAbility

### 10.3 Phone-side changes

- Add the watch bridge service: P2P server, audioOwner, event log, topic/Agent resolution, serialization.
- Bridge resident: long-running task + persistent notification; stays available when the phone is locked/in background; no auto-recovery promised after being swiped away.
- VoicePipeline adds a `releaseMic()` call and `arm()` suppression when `audioOwner=watch`.
- Pinned Agent list sync; lift the pin count limit (currently 4).
- Topic naming supports the `WATCH ·` prefix; TUI block prompt.
- Optional: integrate Wear Engine `startRemoteApp` so the watch can launch the phone app; requires a separate permission application and acceptance.

### 10.4 Installation checklist

1. Watch developer mode → HDC/WLAN debugging
2. PC and watch on the same Wi-Fi, `hdc tconn <IP>:5555`
3. `hdc shell bm get -u` to get the UDID, register the debug device on AGC
4. Create the `com.ronnie.jarviswatch` app on AGC, apply for an independent debug certificate/profile
5. Build the wearable HAP, `hdc install -r`
6. Signing error 9568322 → UDID not in the profile

---

## 11. Milestones and acceptance

| Milestone | Content | Estimate |
|---|---|---|
| M0 | hello world wearable HAP on the watch, verify HDC/signing/installation | 1 day |
| M1 | Wear Engine P2P echo, phone↔watch connected | 1–2 days after permission is granted |
| M2 | Single-turn voice: watch mic → phone ASR → phone TTS → watch display | 2–3 days |
| M3 | Continuous mode + tap-face toggle + text area ESC + audioOwner | 3–5 days |
| M4 | Sync, topics, Agent, TUI block | 3–5 days |
| M5 | Notifications, approval, animation/vibration polish | 2–3 days |

### Acceptance table

| # | Acceptance item | Pass criteria |
|---|---|---|
| A1 | Installation | Can install and launch the hello world HAP on WATCH 6 |
| A2 | P2P | Watch sends a message, phone receives it within 1 second; vice versa |
| A3 | Continuous mode | Tap face to enter, auto loop; tap face again to exit |
| A4 | End independence | Phone enables continuous, watch doesn't auto-open mic/enter; vice versa |
| A5 | Preemption | One end in continuous, the other end tap face/start only prompts, no preempt |
| A6 | ESC | Text area 1 tap stops current answer/cancels current sentence; 2 taps stops and clears local pending send; neither exits continuous |
| A7 | Single microphone | Only one end capturing at any time |
| A8 | Single speaker | Only one end speaking at any time |
| A9 | Sync | Same topic, both ends' messages, streaming text, and status consistent, ≤1 second |
| A10 | Reconnect | After disconnect/reconnect, catch up without duplicates |
| A11 | Topics | Phone/watch topics mutually visible and switchable; new topic/continue phone/back to watch work |
| A12 | TUI | Watch write only prompts, no forced switch; text can be resent |
| A13 | Agent | Pinned list synced, unlimited; cannot switch while answering |
| A14 | Animation | Idle blink, breathing; listening/thinking/speaking expressions (only eyes and mouth, pure black background); status text uses semantic colors distinguished from white ASR/TTS text; pauses when screen is off |
| A15 | Battery life | Continuous mode auto-exits after 30s of silence; no background resident sync |
| A16 | Phone bridge | Watch usable when phone is locked/in background; after swiping away the phone app the watch clearly prompts "Phone app not running", no silent failure |
| A17 | Circular text | Replies wrap adaptively line by line narrowing to the round screen; 5-line body, on overflow line 6 `… …`; no clipping, no leading punctuation |

---

## 12. Risks and open questions

1. **Wear Engine individual developer P2P approval**: 1–2 weeks, may be asked for additional materials; submit first.
2. **P2P throughput/latency**: 4KB per message, 16k PCM about 8 messages/second; needs real-device testing; if insufficient, switch to Opus or per-sentence file transfer.
3. **Watch mic pickup in car/outdoors**: car mic is unavailable, watch mic needs real SNR testing.
4. **Watch continuous mode power consumption**: long-running task + microphone; needs real hourly power testing, shorten auto-exit time if necessary.
5. **Phone background survival**: whether the existing long-running task is sufficient; if the bridge is killed the watch disconnects.
6. **Pinned Agent limit**: phone currently has 4, needs lifting; ArcList performance with many pins.
7. **Output end**: v1 uses phone sound; watch sound needs audio return, listed as a v1.1 option.
8. **TUI/Codex active writer**: only prompt, no switch, to avoid double writes.
9. **HarmonyOS API 26 details**: Wear Engine, long-running task, and audio routing subject to real device.
10. **Phone bridge killed**: after the user swipes away the phone app or the system reclaims it for power saving, the watch is unavailable; v1 only prompts, no auto-recovery promised; `startRemoteApp` requires a separate application and verification.

---

## 13. References

- Wear Engine access application: https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/wearengine_apply
- Wearable real-device debugging: https://developer.huawei.com/consumer/cn/doc/harmonyOS-faqs/faqs-app-debugging-76
- Long-running task: https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/continuous-task
- Background recording: https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/background-recording
- Crown event: https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/arkts-common-events-crown-event
