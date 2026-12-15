<p align="center"><img src="docs/narval.png" width="220" alt="Narval, a narwhal seal with a ring on its horn"></p>

<h1 align="center">Narval</h1>
<p align="center"><b>Talk to your ring. Your idea is already on its way.</b><br>Native iPhone client for the SR116 voice recorder ring</p>

<p align="center"><img src="docs/escucha.gif" width="240" alt="The seal claps while you talk"> <img src="docs/pesca.gif" width="240" alt="The seal swims back with your note"></p>

## Why

There are rings with a microphone, sensors, Bluetooth and a battery for around €15. The hardware is good. What they're missing is software that brings them to life.

So we took one and asked a simple question: **how far can a cheap ring go if you change the app?**

Much further than it looks.

## Platforms

| Platform | Status |
|---|---|
| **iPhone** (iOS 18+) | Source available here, not on the App Store yet |
| **Android** | **Coming soon** |

## Pipeline

```
ring mic ─ Opus ─▶ ring flash ─ BLE ─▶ RingSync ─▶ disk queue ─▶ on-device speech ─▶ webhook
```

- **Transport:** CoreBluetooth, with the `bluetooth-central` background mode and state restoration.
- **Audio:** raw Opus frames decoded with Apple's built-in codec and stored as WAV.
- **Transcription:** `SFSpeechRecognizer` with `requiresOnDeviceRecognition`. Audio never leaves the phone.
- **Titles and summaries:** Apple's Foundation Models on iOS 26+, when available.
- **Delivery:** HTTPS webhook, backed by a persistent queue that retries when the network returns.
- **Health:** steps, heart rate, SpO₂ and motion-based sleep, read from the ring's history and plotted with Swift Charts.
- **Dependencies:** no third-party libraries.

## Protocol notes

Everything runs over GATT service `56FF`: write to `33F3`, subscribe to `33F4`. Frames are little-endian and may span several notifications, so the parser resyncs on the magic bytes.

```
FE FC | cmd u16 | total u16 | current u16 | length u16 | payload
```

| Command | Purpose |
|---|---|
| `0x2F` | Recorder state, as bit flags: `0x10` started, `0x20` transferring, `0x40` ended |
| `0x40` | Abort or clear a residual transfer |
| `0x3D` | Number of stored recordings |
| `0x34` | Pull a recording |
| `0x36` | Delete the recording just pulled, with the remaining count as `u16` |
| `0x3E` | Heartbeat, sent every 2 s during a transfer |
| `0x1D` | Today's steps, kcal and metres |
| `0x24` / `0x22` | Daily history: heart rate and SpO₂ / sleep |

An audio payload is a 6-byte timestamp followed by 40-byte Opus frames: 16 kHz, mono, 20 ms each.

## Engineering notes

**Never lose a note.** `RingSync` is a pure state machine: packets go in, actions come out, with no Bluetooth inside. A recording is deleted from the ring only after it has been written to disk. If a packet is missing, the partial file is dropped and the pull is retried.

**Recount before deleting.** You can record while an earlier note is still downloading, so the count read at the start goes stale. Narval asks again right before each `0x36`.

**Quirks seen on real hardware:**
- The ring ignored `0x36` for a recording that hadn't been fully transferred.
- After a delete, it starts streaming the next recording unprompted. Requesting it again corrupts the transfer.
- Our longest recording stopped at exactly 30 minutes: 7,500 packets, about 6 minutes to download.

**Animating the Dynamic Island.** Live Activities can't run custom animation loops, but they do render system-driven timers. `Parpadeo.ttf` is a font whose last digit draws a solid block when even and nothing when odd. Each of the 12 frames is masked by two timers with offset phases, and they only overlap for 1/6 s. The result is a 2-second loop at 6 fps with no app code running. The frames come from a signed distance field rendered in Metal (`tools/foca`).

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

## Webhook

Set the URL and key in the app's settings. The key is stored in the iPhone's keychain.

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

Any `2xx` response marks the note as sent.

## Layout

| Path | Contents |
|---|---|
| `Sources/RingCore` | BLE client, protocol, sync state machine, audio, queue |
| `Sources/ringcheck` | Core checks. They need a real ring capture, not included because it contains voice |
| `App` | SwiftUI app |
| `Isla` | Dynamic Island widget and timer font |
| `tools/foca` | Seal renderer and font generator |

## Known limits

- Prototype, tested with **one ring** (SR116, firmware 152) and an iPhone 16 Plus.
- Receiving notes with the phone locked still needs proper testing.
- Recording starts and stops with four taps. Hold-to-talk didn't work on this firmware.
- Health data is indicative only and not meant for diagnosis.
- The interface and the dictation are in Spanish for now.

Independent project, not affiliated with the ring's manufacturer.

---

**by Nacho Márquez** · [ignacio@ruralhackers.com](mailto:ignacio@ruralhackers.com)

Got one of these rings in a drawer, or do you make them? I'd love to hear from you.
