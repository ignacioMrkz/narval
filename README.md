<p align="center"><img src="docs/narval.png" width="460" alt="Narval, a narwhal seal with a ring on its horn"></p>

<h1 align="center">Narval</h1>
<p align="center"><b>Turn your SR116 into an open source AI ring.</b><br>Tap, talk, and your AI agent gets to work.</p>
<p align="center">📱 <b>iPhone only for now.</b> Android coming soon.</p>

## Why

The SR116 is a €20 ring with a microphone, sensors, Bluetooth and a battery. The hardware is good. What it's missing is software that brings it to life.

Narval replaces the vendor's app with an open one and runs on the Custom Narval firmware. Same ring, but now your voice goes wherever you want: your own AI agent, your automations, your rules.

## Platforms

| Platform | Status |
|---|---|
| **iPhone** (iOS 18+) | Open source, build it with Xcode |
| **Android** | **Coming soon** |

## Custom firmware required

**NARVAL DOES NOT WORK WITH THE STOCK FIRMWARE.** Flash the Custom Narval firmware on your ring first: **[flash your ring →](https://github.com/ignacioMrkz/flashing-narval)**

## What it does

- **Captures ideas.** Four taps, talk, four taps. The note downloads itself to your iPhone.
- **Understands them on the device.** Speech becomes text on the phone, and Apple's on-device model adds a title and a summary when available. The audio never leaves your iPhone.
- **Puts your AI to work.** The text goes to any agent that accepts a webhook, so a note can become a task, an answer or a next step. Offline notes wait in a queue.
- **Remembers for you.** Hold the ring and ask "Hey Narval, what did I say about the trip?". It searches your notes on the phone and answers out loud.
- **Interprets.** "Hey Narval, Chinese mode" turns the ring into a Spanish/English ↔ Chinese interpreter, on the device, with pinyin. Tap 4 times and your iPhone listens and translates as you talk. Nothing is saved or sent. Needs iOS 26.
- **Tracks your health data.** Steps, heart rate, blood oxygen on demand and sleep, with history kept on your phone.

```
ring  ──Bluetooth──▶  iPhone  ──speech to text──▶  webhook  ──▶  your AI agent
```

## How it was built

No documentation. No SDK. A factory that said "we make the hardware, you bring the software." This is how a €20 ring got a brain.

### 1. Sending in a probe

The ring speaks Bluetooth, but nothing says what to tell it or what its answers mean. So I sent in a probe: a small read-only script on a Mac that fired one command at a time at a real ring and logged every byte that came back. Command by command, the language appeared. Every message follows the same shape:

```
FE FC | command | total packets | current packet | length | data
```

### 2. Pulling the voice out

Recordings come out shattered into hundreds of packets. There is no audio file inside, only raw Opus frames: 40 bytes, 20 ms each. Put them back in order, decode them, and a voice comes out.

First full test: a 27.6-second note, 1,380 frames, not a single one broken.

### 3. Trying to dump the firmware

Then came the wall. The ring could record, but it wouldn't stream its own microphone. The answer had to be inside the firmware, so I went after it.

It was a maze. The factory had no source code. The firmware vendor's update servers had nothing for this model. The chip wouldn't simply hand over its memory. The only way in was a firmware image from a sister model, decrypted and disassembled into tens of thousands of RISC-V instructions, read one function at a time.

Hidden in there: hold-to-talk with the ring's own microphone. The hardware could always do it. The stock firmware just never let it.

### 4. The point of no return

There was no backup of the original firmware, and no way back. The first ring was flashed anyway: 726 blocks over Bluetooth, 136 seconds of silence. It booted. Hold-to-talk worked. That firmware is now Custom Narval.

### 5. Watching how it really behaves

Some things only show up with the hardware in your hand. Tapping, holding, recording during a download, cutting the connection halfway. The ring revealed that:

- It can record and transfer at the same time.
- It won't delete a note that hasn't been fully downloaded.
- It stops talking if the app goes quiet for a few seconds.

### 6. Those findings became the rules of the app

A note leaves the ring only once it's safe on the iPhone. If a single packet is missing, the download starts again. The sync logic lives apart from Bluetooth, so it can be tested on a Mac by replaying a real capture from the ring.

### 7. Turning it into an app

With the ring finally talking, the rest is a native Swift app: CoreBluetooth in the background, Apple's on-device speech recognition, and a webhook to connect any AI agent. No third-party libraries.

## Build

You need a Mac with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/ignacioMrkz/narval.git
cd narval
brew install xcodegen
TEAM_ID=YOUR_APPLE_TEAM xcodegen generate
open Anillo.xcodeproj
```

Replace the `app.anillo.voz116` identifiers in `project.yml` with your own. With a free Apple account, the app expires after 7 days and has to be reinstalled. With [AltStore](https://altstore.io) you can easily renew it from the iPhone itself, no cable needed (AltServer has to be running on a computer on the same Wi-Fi). Close the vendor's app first: both compete for the same recordings.

## Connecting to an agent

Narval sends every note to your agent through a webhook. In the app, go to **Settings**, turn on your bot and paste what it gives you. Tap **Test** to check it works.

### Grok Bot

Send this prompt to Grok Bot:

```
Create a routine called "Narval" with a webhook trigger. Every time it
receives a voice note from my ring, read the "text" field, figure out
what I want (an idea, a task, a reminder or a question) and act on it.
When you're done, give me the webhook URL and its secret key so I can
paste them into Narval.
```

Paste the **URL** and the **key** into Narval.

### MausBot

Send this prompt to your MausBot:

```
Turn on the Bot API for this bot so my Narval ring can send you voice
notes. Then give me the full curl command with the address and the
Bearer key. Every message that arrives from Narval is a voice note:
figure out what I want and act on it.
```

Paste the **whole command** into Narval: it pulls out the address and the key by itself. If the bot can't turn on the API itself, do it by hand: bot settings → Advanced → Access → Bot API. If your MausBot is on Tailscale, the iPhone must be connected to it too.

### Any other agent

Any HTTPS webhook works. Each note arrives as a `POST` with JSON, the key in the `Authorization: Bearer` header and an `Idempotency-Key` so a note is never processed twice:

```json
{ "id": "…", "text": "the transcription", "source": "narval",
  "recordedAt": "2026-12-18T10:00:00Z", "duration": 12.5 }
```

Only the text is sent. The audio never leaves your iPhone.

## License

[MIT](LICENSE). Use it, change it, build on it.

---

**by [Nacho Márquez](https://github.com/ignacioMrkz)** · [ignacio@ruralhackers.com](mailto:ignacio@ruralhackers.com)
