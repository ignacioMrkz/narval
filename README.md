<p align="center"><img src="docs/narval.png" width="220" alt="Narval, a narwhal seal with a ring on its horn"></p>

<h1 align="center">Narval</h1>
<p align="center"><b>Talk to your ring. Your idea is already on its way.</b><br>Native iPhone client for the SR116 voice recorder ring</p>

<p align="center"><img src="docs/escucha.gif" width="240" alt="The seal claps while you talk"> <img src="docs/pesca.gif" width="240" alt="The seal swims back with your note"></p>

## Why

There are rings with a microphone, sensors, Bluetooth and a battery for around €15. The hardware is good. What they're missing is software that brings them to life.

Narval is an attempt to find out how far a cheap ring can go when you change the app.

## Platforms

| Platform | Status |
|---|---|
| **iPhone** (iOS 18+) | Source available here, not on the App Store yet |
| **Android** | **Coming soon** |

## Architecture

```
SR116 ──BLE──▶ RingClient ──▶ RingParser ──▶ RingSync ──▶ Outbox ──▶ Transcriber ──▶ Webhook
               CoreBluetooth  framing        state        WAV+JSON   on-device       HTTPS
                                             machine      on disk    speech          POST
```

| Component | Responsibility |
|---|---|
| `RingClient` | CoreBluetooth central, discovery, reconnection, state restoration, timers |
| `RingParser` | Reassembles frames split or merged across notifications; resyncs on the magic bytes |
| `RingSync` | Pure value-type state machine. Input: packets. Output: actions. No I/O |
| `RingAudio` | Opus to 16-bit PCM WAV through `AVAudioConverter` |
| `Outbox` | Actor-isolated persistent queue, one JSON and one WAV per note |
| `HealthStore` | Deduplicated time series for heart rate, SpO₂, steps and sleep |

Written in Swift and SwiftUI with no third-party dependencies.

## BLE protocol

| | UUID |
|---|---|
| Service | `56FF` |
| Write without response | `33F3` |
| Notify | `33F4` |
| Battery level | `180F` / `2A19` |

### Framing

All integers are little-endian.

| Offset | Size | Field |
|---|---|---|
| 0 | 2 | Magic `FE FC` |
| 2 | 2 | Command |
| 4 | 2 | Total packets |
| 6 | 2 | Current packet, 1-based |
| 8 | 2 | Payload length |
| 10 | n | Payload |

### Commands

| Opcode | Payload | Description |
|---|---|---|
| `0x01` | 6-byte local-time epoch, `00` | Set clock |
| `0x06` | `00 00` | Battery; reply is `[percent, charging]` |
| `0x07` / `0x0B` | none / last byte is bpm | Start heart rate / result |
| `0x17` / `0x18` | `01` / last byte is % | Start SpO₂ / result |
| `0x08` | none | Stop measurement |
| `0x1D` | none | Steps, kcal and metres for the current day |
| `0x1E` | `startH startM endH endM enable interval` | Automatic measurement |
| `0x22` | day offset, 0–6 | Sleep history |
| `0x24` | day offset, 0–6 | Heart rate and SpO₂ history |
| `0x28` | `01` press, `02` release | Button event |
| `0x2F` | bit field | Recorder state |
| `0x34` | none | Request a recording |
| `0x36` | remaining count, `u16` | Delete the transferred recording |
| `0x3D` | none | Stored recording count, `u16` |
| `0x3E` | none | Heartbeat |
| `0x40` | none | Abort transfer |

`0x2F` bits: `0x10` recording started, `0x20` transfer active, `0x40` recording ended. They can be combined, since the ring records and transfers concurrently.

### Payloads

| Type | Layout |
|---|---|
| Audio (`0x34`) | `u32` timestamp, `00 00`, then N × 40-byte Opus frames (16 kHz, mono, 20 ms) |
| Steps (`0x1D`) | `u32` timestamp, `00 00`, `u32` steps, `u16` kcal, `u16` metres |
| Health record (`0x24`) | 14 bytes: `u32` timestamp, `00 00`, bpm, SpO₂, 6 bytes not decoded |
| Sleep record (`0x22`) | 8 bytes per 5 min: `u32` timestamp, `00 00`, motion, state (0 asleep, 1 restless, 2 awake) |

The ring stores local wall-clock time. Narval logs each UTC offset it sets, so existing records keep their absolute time after a time zone change.

## Sync state machine

```
idle ──0x40, 1.2 s──▶ counting ──0x3D > 0──▶ pulling ──current == total──▶ saving
  ▲                      ▲                                                   │
  └──────0x3D == 0───────┤                                             written to disk
                         └────0x36, 0.8 s──── clearing ◀──────0x3D───────────┘
```

- **Durability:** `0x36` is sent only after the WAV and its metadata have been written.
- **Integrity:** a recording is accepted only if every packet from 1 to `total` was received. Otherwise it is discarded locally and kept on the ring.
- **Stale counts:** the count is read again before each delete, because new recordings can be added mid-transfer. Deletion waits while the ring is recording.
- **Idempotency:** a recording matching the last saved timestamp and frame count is not stored twice.
- **Keep-alive:** `0x3E` every 2 s while syncing.
- **Timeout:** 10 s without progress aborts the transfer. It is retried after 3 s, up to three times.

Firmware 152 behaviour the client accounts for:

- `0x36` has no effect on a partially transferred recording.
- After a delete, the next recording is streamed without a request. Sending `0x34` at that point interrupts it.
- Throughput is about 20 packets/s, each carrying 240 ms of audio: roughly 5× real time.

## Processing and delivery

- **Speech:** `SFSpeechRecognizer` with `requiresOnDeviceRecognition`. Pending notes are processed shortest first, with up to three attempts.
- **Titles and summaries:** guided generation with Foundation Models on iOS 26+, when the model is available.
- **Storage:** files use `completeUntilFirstUserAuthentication`, so they stay accessible in the background after the first unlock.
- **Credentials:** stored in the keychain, limited to this device.
- **Retries:** unsent notes are retried when the network returns, a new note arrives or the app becomes active.

### Webhook

```http
POST /your-webhook
Authorization: Bearer YOUR_KEY
Content-Type: application/json
Idempotency-Key: <note id>

{
  "id": "…",
  "text": "Buy batteries",
  "context": "Buy batteries",
  "source": "narval",
  "recordedAt": "2026-12-15T13:01:48Z",
  "duration": 17.0
}
```

HTTPS is required. Any `2xx` response marks the note as sent.

## Dynamic Island animation

Live Activities do not run custom animation loops, but the system does keep timer text up to date. The animation is built on that:

1. `Parpadeo.ttf` maps even digits to a solid block and odd digits to an empty glyph. A contextual substitution hides every character except the last digit, giving a 1 s on, 1 s off square wave.
2. Each of the 12 frames is masked by the intersection of two timers. For frame *i*, their phases are *i*/6 s and (*i*+1)/6 − 1 s.
3. Both masks are opaque together for 1/6 s in every 2 s period, so one frame is visible at a time.

The result is a 6 fps loop that needs no activity updates. Frames are ray-marched from a signed distance field in a Metal compute shader (`tools/foca`).

Live Activities can only be started in the foreground, so an idle one is kept ready and updated from the background.

## Build

You need a Mac with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/ignacioMrkz/narval.git
cd narval
brew install xcodegen
TEAM_ID=YOUR_APPLE_TEAM xcodegen generate
open Anillo.xcodeproj
```

Replace the `app.anillo.voz116` identifiers in `project.yml` with your own. With a free Apple account, the app expires after 7 days and has to be reinstalled. Close the vendor's app first: both compete for the same recordings.

## Repository layout

| Path | Contents |
|---|---|
| `Sources/RingCore` | BLE client, protocol, sync, audio, queue |
| `Sources/ringcheck` | Core checks; require a ring capture, not included |
| `App` | SwiftUI app |
| `Isla` | Live Activity extension and timer font |
| `tools/foca` | Frame renderer and font generator |

## Known limits

- Tested with one SR116 (firmware 152) and an iPhone 16 Plus.
- Delivery with the phone locked has not been fully validated.
- Force-quitting the app stops background sync.
- Recording is toggled with four taps. Hold-to-talk produced no ring audio on this firmware.
- The interface and speech recognition are Spanish only.
- Health data is indicative and not intended for diagnosis.

Independent project, not affiliated with the ring's manufacturer.

---

**by Nacho Márquez** · [ignacio@ruralhackers.com](mailto:ignacio@ruralhackers.com)

Got one of these rings in a drawer, or do you make them? I'd love to hear from you.
