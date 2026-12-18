<p align="center"><img src="docs/narval.png" width="460" alt="Narval, a narwhal seal with a ring on its horn"></p>

<h1 align="center">Narval</h1>
<p align="center"><b>Turn your SR116 into an open source AI ring.</b><br>Tap, talk, and your AI agent gets to work.</p>

## Why

The SR116 is a €15 ring with a microphone, sensors, Bluetooth and a battery. The hardware is good. What it's missing is software that brings it to life.

Narval replaces the vendor's app with an open one. Same ring, no firmware changes, but now your voice goes wherever you want: your own AI agent, your automations, your rules.

## Platforms

| Platform | Status |
|---|---|
| **iPhone** (iOS 18+) | Open source, build it with Xcode |
| **Android** | **Coming soon** |

## Custom firmware

Narval works with the ring's stock firmware. Hold-to-talk with the ring's own microphone, and everything that starts with "Hey Narval", need the Custom Narval firmware: **[flash your ring →](https://github.com/ignacioMrkz/flashing-narval)**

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

### 1. Talking to the ring

The ring has no public documentation. It exposes a Bluetooth service with one channel to write commands and another to receive replies, but nothing tells you what to send or what the answers mean.

The starting point was what was already publicly known about the protocol. From there, small scripts on a Mac sent one command at a time to a real ring and logged every byte that came back. Each message turned out to follow the same structure:

```
FE FC | command | total packets | current packet | length | data
```

### 2. Getting the audio out

Recordings arrive split into hundreds of packets. Inside there is no audio file, just raw Opus frames of 40 bytes, 20 ms each. Put back in order and decoded, they become a normal WAV.

The first full test was a 27.6-second note: 1,380 frames, all valid.

### 3. Watching how it really behaves

Some things only show up with the hardware in your hand. Tapping, holding, recording during a download or cutting the connection halfway revealed that:

- The ring can record and transfer at the same time.
- It won't delete a note that hasn't been fully downloaded.
- It stops sending if the app goes quiet for a few seconds.

### 4. Making it reliable

Those findings became the rules of the app. A note is deleted from the ring only once it's saved on the iPhone. If a packet is missing, the download starts again. The sync logic is separate from Bluetooth, so it can be tested on a Mac by replaying a real capture.

### 5. Turning it into an app

With the protocol working, the rest is a native Swift app: CoreBluetooth in the background, Apple's on-device speech recognition, and a webhook to connect any AI agent. No third-party libraries.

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

## Connect your AI

Add your webhook URL and key in the app's settings. Each note arrives as JSON, with the transcription in `text` and the key in the `Authorization: Bearer` header.

## License

[MIT](LICENSE). Use it, change it, build on it.

---

**by [Nacho Márquez](https://github.com/ignacioMrkz)** · [ignacio@ruralhackers.com](mailto:ignacio@ruralhackers.com)
