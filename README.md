<p align="center"><img src="docs/narval.png" width="220" alt="Narval, a narwhal seal with a ring on its horn"></p>

<h1 align="center">Narval</h1>
<p align="center"><b>Talk to your ring. Your idea is already on its way.</b><br>Native iPhone client for the SR116 voice recorder ring</p>

## Why

There are rings with a microphone, sensors, Bluetooth and a battery for around €15. The hardware is good. What they're missing is software that brings them to life.

Narval is an attempt to find out how far a cheap ring can go when you change the app.

## Platforms

| Platform | Status |
|---|---|
| **iPhone** (iOS 18+) | Source available here, not on the App Store yet |
| **Android** | **Coming soon** |

## What it does

- Downloads voice notes from the ring over Bluetooth.
- Transcribes them on the iPhone. The audio never leaves the phone.
- Sends the text to your bot through a webhook, and queues it when you're offline.
- Shows steps, heart rate, blood oxygen and sleep, with history.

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

With the protocol working, the rest is a native Swift app: CoreBluetooth in the background, Apple's on-device speech recognition, and a webhook to connect any bot. No third-party libraries.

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

## Connect your bot

Add your webhook URL and key in the app's settings. Each note arrives as JSON, with the transcription in `text` and the key in the `Authorization: Bearer` header.

---

**by Nacho Márquez** · [ignacio@ruralhackers.com](mailto:ignacio@ruralhackers.com)
