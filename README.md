<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" height="128" alt="TeXsurd icon">
</p>

<h1 align="center">TeXsurd</h1>

<p align="center">
  LaTeX equations for any Mac app. A native, modern successor to
  <a href="https://www.chachatelier.fr/latexit/">LaTeXiT</a>.
</p>

<p align="center">
  Part of <a href="https://texsuite.amplify.app">TeXquoin</a>, which sets up LaTeX on your Mac together with TeXgalley and TeXibid.
</p>

Type LaTeX, see it typeset as you go, and drag the tightly cropped equation into
Keynote, Pages, Word or the Finder. The equation keeps its LaTeX inside, so you can
open it again later and edit it, in TeXsurd or in LaTeXiT.

<p align="center">
  <img src="docs/screenshot.png" width="852" alt="TeXsurd: the equation history on the left, the typeset equation at the top, and its LaTeX in the editor below">
</p>

> **Status:** early (0.2). Bug reports are welcome.

## Highlights

- **Live preview.** Typing typesets after a short pause. Errors point at the right line
  of your preamble or equation.
- **Every format.** PDF, PDF with outlined fonts, EPS, PNG, TIFF, JPEG, SVG, MathML, RTFD
  and plain text, by drag, copy or export.
- **Drag several at once.** Selected equations become one named file each, and a library
  folder becomes a folder of files.
- **History and library.** Every equation you typeset is kept by day. Save the ones you
  reuse in folders, with names and comments.
- **From any app.** The Services menu typesets the LaTeX you select in another app, or
  turns equations back into LaTeX. Quick Typeset does the same from the menu bar.
- **Fits your setup.** pdfLaTeX, XeLaTeX, LuaLaTeX or LaTeX + dvipdf, with your own
  preambles, templates and scripts, and 12 symbol palettes.
- **Fast.** One TeX run per equation and precompiled preambles: about 0.26 s for a typical
  equation on an Apple silicon Mac, once TeX has warmed up.
- **Part of macOS.** Shortcuts actions, Spotlight search for your equations, and a
  Liquid Glass design.

## Coming from LaTeXiT

On first launch TeXsurd offers to import LaTeXiT's history, library and settings. It only
reads LaTeXiT's files and never changes them. Equations made with either app open in the other.

Nearly all of LaTeXiT's features are here. The main ones left out are LinkBack, plug-ins and
the translations: TeXsurd is in English only.
[docs/LaTeXiT-parity.md](docs/LaTeXiT-parity.md) goes through them one by one.

## Requirements

- macOS 27 or later, on a Mac with Apple silicon
- A TeX distribution, such as [MacTeX](https://tug.org/mactex/). EPS and outlined-font PDF
  also need Ghostscript, which MacTeX includes.

## Installing

1. Download `TeXsurd.zip` from the [latest release](https://github.com/GreyNinja92/TeXsurd/releases/latest),
   open it, and move TeXsurd to your Applications folder.
2. Open TeXsurd. macOS blocks it the first time, because it isn't notarized by Apple.
3. Go to System Settings ▸ Privacy & Security, scroll down, and click **Open Anyway**.

You only need to do this once per download. If you'd rather not, build it yourself.

TeXsurd asks GitHub once a day whether there's a newer version, and offers to open its download
page. It sends nothing about you, and you can turn it off in Settings ▸ General.

## Building

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project TeXsurd.xcodeproj -scheme TeXsurd -configuration Release -derivedDataPath build build
open build/Build/Products/Release/TeXsurd.app
```

The Xcode project, `Info.plist` and entitlements are generated from `project.yml` and
aren't checked in. To change them, edit `project.yml` and run `xcodegen generate` again.

## Keyboard shortcuts

| | |
|---|---|
| ⌘T | Typeset and add to the history |
| ⇧⌘T / ⌥⌘T | Typeset and copy / typeset and export again |
| ⇧⌘N | New from clipboard |
| ⌥⌘V | Paste an equation to edit it |
| ⌘S / ⌥⌘S | Export / export again |
| ⇧⌘L | Add to library |
| ⌃⌘0 to ⌃⌘4 | Mode: Auto, Align, Display, Inline, Text |
| ⌃⌘= / ⌃⌘− | Larger / smaller equation |
| ⌘/ / ⌥⌘/ | Comment / uncomment |
| ⇧⌘P | Show or hide the preamble |
| ⌥⌘H / ⌥⌘B / ⌥⌘P | History / library / palettes |
| ⌥⌘L | Show the log |

In other apps, with LaTeX selected: ⇧⌘D typesets it as a display equation, ⇧⌘I inline, and
⇧⌘E typesets every equation in the text. Change these in System Settings ▸ Keyboard ▸
Keyboard Shortcuts ▸ Services.

## Development

- **`Sources/TeXsurdCore`** is a Swift package with everything that doesn't need a window:
  typesetting, cropping, export, metadata, the library and the LaTeXiT importer.
- **`App`** is the SwiftUI app.
- **`Tests`** covers the core. The tests that typeset need TeX, and are skipped without it.
- **`Tools/make-icon.swift`** draws the app icon.

```bash
swift test
```

## Licence

TeXsurd is distributed under the [CeCILL v2 licence](LICENSE), which is compatible with the
GPL, because it includes LaTeXiT's palettes and keyword list.
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) lists the files that come from other projects.

LaTeXiT is by Pierre Chatelier. TeXsurd is not affiliated with it.
