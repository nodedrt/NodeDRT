# Node Scene

**The scene-referred little brother of Node DRT**, for DaVinci Resolve Studio
on macOS, built as an OpenFX plugin. It carries Node DRT's grading tools
(White, Color, Density, Trims, Skin, Grain) **without display rendering and
without film looks**: it takes the log of your timeline and outputs the same
log, for the DRT or output transform of your choice placed after it.

**Get the built, signed plugin:** <https://node-drt.lemonsqueezy.com>

Free software under the **GNU General Public License, version 3 or later** —
all of it, not part of it. This folder is the **complete corresponding source**
of the `NodeScene.ofx.bundle` that is distributed: what is here builds the
binary that ships, with the same compiler flags.

---

## Where it comes from

```
OpenDRT v1.0.1 — Jed Smith — GPLv3
        │
        ▼
NODE_DRT.dctl — Samuel Drouin — a modified version of OpenDRT
        │
        ▼
Node DRT — the OpenFX plugin built from that DCTL
        │
        ▼
Node Scene — this plugin, the same code with the display rendering
             and the film looks switched off
```

Node Scene still contains OpenDRT's code, so Jed Smith's licence covers it.
He is not responsible for the changes made here, and this project is not
affiliated with him. <https://github.com/jedypod/open-display-transform>

---

## What it does

- **Neutral by design**: every control at zero, the picture comes out exactly
  as it went in (18 % grey stays at 0.336 in DaVinci Intermediate).
- **Input**: 16 camera gamuts and 10 log curves; DaVinci Wide Gamut /
  Intermediate by default. The output is log in the same space.
- **White**, **Color**, **Density**, **Trims** (with Curve View), **Skin**
  - NODE_SKIN since December 2026: qualifier-style matte with Show Mask and
  Skin Check, Skin Line, skin Saturation, Luminance, Contrast, R G B and Red
  Balance in linear light, face lighting by zone read on the local skin colour
  (steady on playback), Skin Intensity, Bypass; sliders stay fluid while
  dragged) and **Grain**.
- Every sub-section has its own Reset.

Metal on Apple Silicon and Intel (universal binary). macOS 11+, DaVinci
Resolve **Studio** 18+. Its own plugin identifier: installs next to Node DRT.

---

## Building

macOS, Xcode Command Line Tools (`xcode-select --install`), Python 3.

```sh
cd node-scene
./build.sh            # build build/NodeScene.ofx.bundle
./build.sh install    # ...and copy it to /Library/OFX/Plugins (asks for your password)
```

Restart Resolve. The effect appears under **OpenFX > Node_One > Node Scene**.

The layout is the same as Node DRT's (see the README at the root of this
repository): `dctl/NODE_DRT.dctl` is the single source of truth, `gen/` is
generated from it, `tools/ui_layout.py` holds the Inspector layout.

---

## Your rights

Use, study, modify and redistribute it, including commercially. The conditions
are that anyone you give a binary to can obtain this source under the same
licence, and that the notices travel with it. Full attribution:
`licenses/NOTICE-NodeDRT.txt`.

---

Copyright © Samuel Drouin. Licensed under the GNU General Public License v3 or
later — see `LICENSE`. Distributed in the hope that it will be useful, but
**without any warranty**.
