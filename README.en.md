<p align="center"><img src="docs/narval.png" width="220" alt="Narval, a narwhal seal with a ring on its horn"></p>

<h1 align="center">Narval</h1>
<p align="center"><b>Talk to your ring. Your idea is already on its way.</b><br>iPhone app for the SR116 voice recorder ring · <a href="README.md">Español</a></p>

Tap the ring four times, talk, tap four times again. Narval picks up the note, turns it into text **on your iPhone** and sends it to your bot.

<p align="center"><img src="docs/escucha.gif" width="240" alt="The seal claps while you talk"> <img src="docs/pesca.gif" width="240" alt="The seal swims back with your note"></p>

## Why

There are rings with a microphone, sensors, Bluetooth and a battery for around €15. The hardware is good. What they're missing is software that brings them to life. So we took one and asked: **how far can a cheap ring go if you change the app?**

## What it does

- Voice notes that download themselves and stay on your iPhone.
- On-device transcription. The audio never leaves the phone.
- Titles and summaries with Apple's on-device model, when available.
- Sends the text to any webhook, and queues it when you're offline.
- Steps, heart rate, blood oxygen and a sleep estimate, with history.
- A seal in the Dynamic Island that claps while you talk and swims back with your note.

## How we got here

It started with a gifted ring, a MacBook and a trip across China.

We talked to the ring from a laptop first, packet by packet. The first win was a 27.6-second note: 1,380 audio frames, none broken. Then we set one rule: **nothing is deleted from the ring until it's safe on the iPhone.**

Then came the scare. The app looked frozen. It wasn't: the ring had been recording for 30 minutes and was sending all 7,500 packets. That's why there's now a progress bar, a timer and a two-minute warning.

And the seal? iOS won't run custom animations in the Dynamic Island, but it will run clocks. So we made a font whose digits are solid blocks, and offset clocks uncover twelve frames one after another. The seal moves because the system thinks it's telling the time.

## Platforms

**iPhone** (iOS 18+): source available here, not on the App Store yet. **Android: coming soon.**

## Build it

You need a Mac with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/ignacioMrkz/narval.git
cd narval
brew install xcodegen
TEAM_ID=YOUR_APPLE_TEAM xcodegen generate
open Anillo.xcodeproj
```

Replace the `app.anillo.voz116` identifiers in `project.yml` with your own. Close the vendor's app first: both compete for the same notes.

## Rough edges

This is a prototype, tested with **one ring** (SR116, firmware 152) and an iPhone 16 Plus. Receiving notes with the phone locked still needs proper testing. Health data is indicative only, not for diagnosis. The app is in Spanish for now. Independent project, not affiliated with the ring's manufacturer.

---

**by Nacho Márquez** · [ignacio@ruralhackers.com](mailto:ignacio@ruralhackers.com)

Got one of these rings in a drawer, or do you make them? I'd love to hear from you.
