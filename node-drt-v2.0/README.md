# Node DRT V2.0

**A film-look display rendering transform (DRT) for DaVinci Resolve Studio on
macOS**, built as an OpenFX plugin. V2.0 is the version after Node DRT v2 (the
source at the root of this repository): same rendering, refined tools, and its
own plugin identifier, so it installs **next to** Node DRT 1.x and v2.

**Get the built, signed plugin:** <https://node-drt.lemonsqueezy.com>

Free software under the **GNU General Public License, version 3 or later** —
all of it, not part of it. This folder is the **complete corresponding source**
of the `NodeDRT3.ofx.bundle` distributed as Node DRT V2.0: what is here builds
the binary that ships, with the same compiler flags.

---

## Where it comes from

```
OpenDRT v1.0.1 — Jed Smith — GPLv3
        │
        ▼
NODE_DRT.dctl — Samuel Drouin — a modified version of OpenDRT
        │
        ▼
Node DRT V2.0 — this OpenFX plugin, built from that DCTL
```

The rendering itself is Jed Smith's work, and his licence covers everything
downstream of it. He is not responsible for the changes made here, and this
project is not affiliated with him. <https://github.com/jedypod/open-display-transform>

---

## What changed since v2

- **Highlight Density** acts earlier on real highlights (skin, sky), not
  mostly on speculars, in Density and in Trims.
- **Skin, rebuilt on NODE_SKIN** (December 2026): the mask and colour of the
  Skin section are now the NODE_SKIN qualifier (Skin Select, Softness, Hue,
  Hue Width, Balance, Tilt, Tint Recovery, Chroma and Luma ranges, Show Mask,
  Skin Check) and its colour engine (Saturation, Luminance,
  Contrast, R, G, B, Red Balance, in linear light). Skin Line stays, now
  weighted by the NODE_SKIN key. Skin Check uses clear solid colours (gold,
  green, magenta), measured on display light - identical on every output.
  Sliders stay fluid (Skin and the rest): kernel variants that read the
  sliders at render time are compiled ahead, in the background, and render
  while you adjust; the fully specialised variant is compiled once the
  settings stop moving and takes over - same picture, faster playback.
  **Light** is rebuilt: the zone and the skin weight are read on the colour
  averaged over 1.7 % of the frame height, decided once, computed on a grid
  and interpolated - steady on playback (no moving dark patches), no banding,
  and about 3x faster than a per-pixel version. Skin settings saved with an
  earlier V2.0 build do not carry over, except Skin Line.
- **A Reset per sub-section** instead of one per section.
- **Faster** Metal rendering, with no change to the picture.

Everything else is described in the README at the root of this repository.

---

## Building

macOS, Xcode Command Line Tools (`xcode-select --install`), Python 3.

```sh
cd node-drt-v2.0
./build.sh            # build build/NodeDRT3.ofx.bundle
./build.sh install    # ...and copy it to /Library/OFX/Plugins (asks for your password)
```

Restart Resolve. The effect appears under **OpenFX > Node_One > Node DRT V2.0**.

`dctl/NODE_DRT.dctl` is the single source of truth, `gen/` is generated from
it, `tools/ui_layout.py` holds the Inspector layout. `resources/drt_off/`
holds the inverse table shipped in the bundle; `tools/drt_off/` regenerates it.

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
