# SoloDP — Dermatoscopy Camera

A small SwiftUI iPhone app for capturing photos through a **dermatoscope**, built
to solve the single biggest problem with using the stock camera (and most
general camera apps) for dermoscopy:

> **The bright illuminated circle in the middle, surrounded by dark corners,
> fools the auto-exposure meter into overexposing — the centre blows out to
> pure white.**

You can see this in the reference shots that motivated the app: `Clipped 73.3%`,
`Mean luma 215/255`, `AE offset +4.46 EV`, and the hint *"Metering fooled by
dark corners — spot-meter + bias will fix."* One frame was 100% white.

## How SoloDP fixes it

1. **Centre metering.** Exposure (and focus) point-of-interest is pinned to the
   middle of the frame — the illuminated field — instead of averaging the dark
   vignette. Tap anywhere to re-meter on that spot.
2. **Highlight protection (Auto mode).** A closed loop watches the centre disc
   and automatically pulls exposure bias **down** while it's clipping, and back
   up if it goes too dark. This is the automated version of the
   "spot-meter + bias" fix.
3. **Manual mode.** Lock ISO and shutter so the constant dermatoscope light
   gives identical, repeatable exposure every shot — no metering involved.
4. **Locks for a fixed rig.** AE Lock, white-balance lock (on by default — the
   dermatoscope LEDs are a constant colour), and manual focus / lens-position
   lock for the dermatoscope's fixed working distance.
5. **Torch off by default.** The dermatoscope supplies its own (often polarized)
   illumination; the phone torch would only wash it out. There's a toggle if you
   ever want it.

A live readout mirrors the diagnostics you're already used to — **ISO, shutter,
bias, centre luma, % clipped, centre-vs-corner** — and the on-screen reticle
turns **red when the centre is clipping** and **green when it's well exposed**,
so you can dial in settings by eye.

## Recommended workflow

- **Quick start:** leave it in **Auto** with *Auto-protect highlights* on. Watch
  the reticle go green and `Clipped` drop to ~0%.
- **Repeatable clinical shots:** switch to **Manual**, raise the shutter
  denominator / lower ISO until `Clipped` reads ~0% and `Centre luma` sits around
  **180–210**, then **AE Lock** and capture. Every photo afterwards is identical.
- If the centre looks soft, enable **Manual focus** and nudge the **Focus**
  slider until the skin detail is crisp, then leave it — the working distance
  doesn't change.

## Build & run

1. Open `SoloDP.xcodeproj` in Xcode 16 or newer.
2. Select your iPhone as the run destination (the camera needs a real device —
   the Simulator has no camera).
3. Set your Apple ID **Team** under *Signing & Capabilities* (the bundle id is
   `com.solodp.SoloDP`; change it if needed).
4. Build & run, then grant **Camera** and **Photos (add)** permission when asked.

Minimum iOS: **17.0**.

## Project layout

| File | Purpose |
|------|---------|
| `SoloDP/SoloDPApp.swift` | App entry point |
| `SoloDP/ContentView.swift` | Camera UI, stats overlay, controls |
| `SoloDP/CameraModel.swift` | Capture session, exposure/focus control, capture & save |
| `SoloDP/CameraPreview.swift` | Live preview layer + tap-to-meter |
| `SoloDP/ExposureAnalyzer.swift` | Centre-vs-corner luma / clipping analysis |

> Note: this is a clinical-photography *capture* aid, not a diagnostic device.
