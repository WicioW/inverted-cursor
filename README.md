<p align="center">
  <img src="assets/AppIcon-1024.png" width="128" alt="InvertedCursor icon">
</p>

<h1 align="center">InvertedCursor</h1>

<p align="center">
  <b>The Windows "inverted" mouse cursor, on macOS.</b><br>
  Every pixel of the mouse pointer takes the opposite color of what is under it,
  so it stands out on any background.
</p>

<p align="center">
  <a href="../../releases/latest"><img src="https://img.shields.io/github/v/release/WicioW/inverted-cursor" alt="Latest release"></a>
  <a href="../../releases"><img src="https://img.shields.io/github/downloads/WicioW/inverted-cursor/total" alt="Downloads"></a>
  <a href="https://wiciow.github.io/inverted-cursor/"><img src="https://img.shields.io/badge/website-try%20it%20in%20your%20browser-black" alt="Website: try it in your browser"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-PolyForm%20Noncommercial-lightgrey" alt="License: PolyForm Noncommercial"></a>
</p>

<p align="center">
  <img src="docs/readme/hero.png" width="800" alt="Inverted mouse cursor on macOS: the arrow pointer over a field of colors: black on light colors, the opposite color on saturated ones, white on dark ones">
</p>

macOS can make the pointer bigger or give it a fixed color, but a fixed color always disappears
on something: a white pointer on a white page, a black I-beam on a dark terminal or in dark mode.
Windows has had the answer for decades: a pointer that inverts whatever is behind
it. InvertedCursor brings that to the Mac, for every pointer shape (arrow, I-beam, hand, resize…).

- **Per pixel, not per pointer**: half over white and half over black, the pointer is half black
  and half white
- **Visible on grey too**, where the classic Windows inversion fades out
- **Helps with low vision**: the pointer stays easy to see at any size, and the text under it
  stays readable
- **No screen recording, no permissions**: the window server does the inversion, the app never
  sees your screen
- Lives in the menu bar, no Dock icon

<p align="center">
  <img src="docs/readme/demo.gif" width="800" alt="The arrow moving across blocks of color, changing color pixel by pixel as it crosses each border">
</p>

> The pictures here are rendered with the app's formulas, not captured: macOS leaves the pointer
> out of screenshots.

## Install

Requires macOS 14 or later. Tested on macOS 27, Apple Silicon; the Intel build is untested.

1. Download [InvertedCursor.dmg](https://github.com/WicioW/inverted-cursor/releases/latest/download/InvertedCursor.dmg)
   (always the latest [release](../../releases/latest)), open it and drag `InvertedCursor.app` to
   `Applications`.
2. Open it. The app is signed and notarized by Apple (from 0.1.11 on), so macOS only asks once
   whether to open an app downloaded from the internet: click **Open**.

The menu bar icon's menu has **Start at Login**, and remembers the mode you pick. Once a day the
app asks GitHub whether a newer release exists and, if so, shows a blue **Update available** row at the
top of the menu. One click downloads the release, checks its SHA-256, replaces the app and restarts it;
nothing installs without that click.
**Check for Updates…** asks at once. On the first launch a short guide opens under the icon; you can
skip it, and open it again with **How to Use InvertedCursor…**. While an update waits, the menu bar
icon is blue. After an update that changes something you can see, a short **What's New** list
opens under the icon once; the menu has it too. A small window that asks for support follows each
update; **Done** closes it.

To stop, choose **Quit** from its menu bar icon: the normal pointer comes back at once.

## Modes

Pick one in the menu bar icon's menu.

<img src="docs/readme/modes.png" width="800" alt="Three modes over a grey ramp and a hue sweep: pure invert fades out on mid-grey, threshold invert and black and white stay visible">

| Mode | Each pixel becomes | Good for |
|---|---|---|
| **Threshold Invert** (default) | Each color channel jumps to the far end: below 46 % → full, above → zero. Keeps the opposite hue. | Everyday use |
| **Black & White** | White on dark, black on light, decided by brightness | Highest contrast |
| **Pure Invert** | `255 − c`, exactly what Windows does | The classic look. Mid-grey inverts to mid-grey, so the pointer vanishes there |
| **Pure Invert + Outline** | Pure invert with a thin black-or-white ring | Exact inversion that survives grey |
| **Fixed Color** | One color: seven in the menu, or any other from **Choose Color…** The edge stays black or white, whichever the background needs | A pointer in your color that still shows on that color |

46 % is where black and white contrast equally with the background (about 4.6 : 1), so the worst
case is still easy to see.

## How it works

Two independent parts, both in [`InvertedCursor/main.swift`](InvertedCursor/main.swift):

1. **The inverted pointer** is a transparent, click-through window above everything. It holds a
   `CABackdropLayer` (the layer behind macOS blur effects) with a color filter instead of a blur,
   masked to the pointer's silhouette and moved to the mouse position on every display refresh.
   The window server applies the filter to whatever is behind the layer.
2. **The real pointer is hidden** by replacing the images of the system's cursors (arrow, I-beam,
   hand, resize…) with transparent ones while the app runs; quitting puts the originals back.
   Each replacement carries a number, so the app knows which shape the system wanted, and that
   becomes the new silhouette. A cursor that is an app's own picture is hidden right after it
   appears instead.

## Compared with other tools

| Tool | What it does | Inverts what is under the pointer? |
|---|---|---|
| macOS pointer settings (Accessibility → Display → Pointer) | Size, one outline color, one fill color | No: the colors are fixed |
| macOS Invert Colors | Inverts the whole screen | No: everything changes, not the pointer |
| [Mousecape](https://github.com/alexzielenski/Mousecape) and cursor themes | Replace the pointer with other pictures | No: an "inverted" theme is a fixed picture. Mousecape's last release is from 2020, with open issues about macOS 26 |
| Cursor highlighters | Draw a ring or spotlight around the pointer | No: the pointer itself is unchanged |
| **InvertedCursor** | Inverts every pixel under the pointer, for every pointer shape | Yes |

## FAQ

### How do I get the Windows inverted mouse pointer on a Mac?
macOS has no such setting: **System Settings → Accessibility → Display → Pointer** offers a size
and two fixed colors. InvertedCursor adds it: install it and the pointer takes the opposite color
of whatever is behind it, like "Inverted" in the Windows mouse pointer settings.

### Does it work with the I-beam text cursor on dark backgrounds?
Yes. Every pointer shape is inverted, so the I-beam is light on a dark editor or terminal and dark
on a white page.

### Does it use private APIs?
Yes, both parts: `CABackdropLayer` / `CAFilter` (QuartzCore) and the cursor functions of SkyLight.
It needs no changes to System Integrity Protection, but a macOS update can break it, and it cannot
go to the App Store.

### Does it record my screen?
No. The app never receives pixels: it asks the window server to draw a filtered copy of what is
behind one small layer. That is why macOS asks for no permission.

### Is it notarized?
Yes, from 0.1.11 on: signed with a Developer ID and notarized by Apple, so macOS opens it without
a warning. Notarization is an automated malware scan, not an App Store review. Older releases are
not notarized: macOS blocks their first launch until you click **Open Anyway** in
**System Settings → Privacy & Security**.

### Can I use it at work?
For noncommercial use, yes. Commercial use needs the author's permission: open an issue.

### How do I uninstall it?
Turn **Start at Login** off, choose **Quit** (the normal pointer comes back), and delete the app.
The app keeps only its settings; to remove them too:
```bash
defaults delete io.github.wiciow.invertedcursor
```

### The pointer is stuck invisible
Quit the app from the menu, or `pkill InvertedCursor`: it restores the pointer on exit. If the app
crashes or is force-quit, a second small process (the same binary, started as a watchdog) notices
and puts the pointer back. If even that was killed, open the app again and quit it: it finds the
saved originals and restores them. Logging out and in also resets every cursor.

### Known limits
- The inverted pointer trails the real position by up to one frame.
- An app's own cursor picture (not one of the system's) can flash for a moment before it is hidden.

## Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`); no Xcode project.

```bash
tools/make-app.sh
```

builds `~/Applications/InvertedCursor.app` and replaces the running copy. A release
(`dist/InvertedCursor-<version>.dmg` and `.zip` + SHA-256; `--publish` also creates the GitHub release):

```bash
tools/release.sh 0.1.0 --publish
```

README pictures: `swiftc -O tools/readme/shots.swift -o .build/shots && .build/shots docs/readme`.
Quit InvertedCursor before this and before a release: both draw the system arrow, which is
transparent while the app runs.

## Credits

The backdrop-layer technique comes from [cursor-fatuus](https://github.com/vinzdef/cursor-fatuus);
hiding the system cursor through SkyLight follows MacCursor and Cursorlight.

## Contributing

Found a bug or have an idea? Open an issue first, then a pull request.

## Support

InvertedCursor is free and stays free. If it helps you, you can buy me a coffee. It's a tip:
it doesn't unlock features or buy priority for issues.

<a href="https://ko-fi.com/wiciow"><img src="https://img.shields.io/badge/Ko--fi-Support%20InvertedCursor-FF5E5B?logo=kofi&logoColor=white" alt="Support InvertedCursor on Ko-fi"></a>

## License

[PolyForm Noncommercial 1.0.0](LICENSE): InvertedCursor is source-available, not open source in the
OSI sense. You may read, change and use it for any noncommercial purpose (personal use, study, hobby
projects, charities, schools). Selling it or using it commercially needs the author's permission:
open an issue.
