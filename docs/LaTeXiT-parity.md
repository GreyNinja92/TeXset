# TeXsurd and LaTeXiT

How TeXsurd compares with [LaTeXiT](https://www.chachatelier.fr/latexit/), feature by feature, and what works differently.

✅ available · ➖ covered another way · ✖ left out

## Features

| LaTeXiT | TeXsurd |
|---|---|
| Preamble + body editor, modes Display / Inline / Text / Align / Auto (eqnarray read from old files) | ✅ same modes, same auto‑detection rules; eqnarray opens as text with the environment written out, as in LaTeXiT |
| Point size, text colour, background colour | ✅ |
| PDFLaTeX, LaTeX + dvipdf, XeLaTeX, LuaLaTeX; program paths and arguments; login shell | ✅ named configurations (several, like LaTeXiT) |
| Pre‑, middle‑ and post‑processing scripts with `$INPUTFILE` etc. | ✅ same variables |
| Margins (per window, “Save as Default”), additional files | ✅ margins from the control bar, defaults in Settings |
| Tight cropping and baseline | ✅ exact baseline from TeX's own box measurement (see below) |
| Error list with line numbers | ✅ errors located in the preamble or body, lines highlighted, click to select |
| Log | ✅ |
| Syntax colouring (light/dark colours, custom text and background), line numbers, spell check, Find, tab inserts spaces | ✅ |
| Completion on backslash from `latex-keywords.plist` | ✅ commands and environments (`\frac` → `\frac{}{}`) |
| Text shortcuts | ✅ |
| Format ▸ Comment / Uncomment, Alignment | ✅ |
| Preambles and body templates (for documents and for services), apply the preamble to open documents | ✅ |
| Palettes (12), install `.latexpalette` files | ✅ LaTeXiT's own palettes; third‑party palettes install too. Packages a symbol needs are added to the preamble |
| History: search, pause (LaTeXiT’s lock), smart history (keep only equations that are used), delete old entries, re‑typeset, copy/cut/paste, undo, preview panel, export the selection, save and open in TeXsurd or LaTeXiT property‑list format | ✅ |
| Library: folders, drag to reorder, rename, comments, search, row styles, re‑typeset, copy/cut/paste, undo, preview panel, “linked” equations, replace with current equation, open/save, import (add or replace) and export (selection or all) as TeXsurd, LaTeXiT property list or LaTeX source (commented preambles, comments, flat titles), import the equations of a `.tex` document | ✅ |
| Encapsulations (`@` title, `#` source) for dragging as text | ✅ |
| Export: PDF, PDF without embedded fonts, EPS, TIFF, PNG, JPEG, MathML, SVG, Text, RTFD | ✅ all ten |
| Export options: JPEG quality/background, scale %, background colour, text parts, Ghostscript device and PDF level | ✅ plus a bitmap resolution setting |
| Drag out and Copy As in any format, with the format switchable during work (drag filter window); drop equations in | ✅ a format chip under the preview; Finder drops create named files, one per selected row, and a library folder becomes a folder of files |
| Open PDF/TIFF/PNG/JPEG/SVG/HTML/TeX to edit the equation inside; paste or drop an equation (also from rich text) on the preview; drop a colour for the background; drop an equation or colour on the editor to insert its LaTeX or `\color` | ✅ |
| Embedded metadata (annotation, `/Preamble (ESannop…)` object, invisible `<latexit sha1_base64>` text or curves, EXIF, SVG/HTML comments) | ✅ written and read in all of LaTeXiT's forms, so files go both ways |
| New from Clipboard; LaTeX it! and put into clipboard; LaTeX it! and re‑export | ✅ ⇧⌘N, ⇧⌘T, ⌥⌘T |
| Synchronise a `.tex` file (two‑way), background files for new documents (preamble/environment/body), before/after load/save scripts | ✅ |
| Services: typeset display/inline/text/align (in place or to the clipboard), typeset every equation in a text, un‑typeset; attachments in the drag format | ✅ 11 services; respect colour, size and baseline; regular‑expression filters |
| Automator “Create Equations” action (text or files) | ✅ replaced by Shortcuts actions *Typeset LaTeX*, *Typeset LaTeX Files* and *Get LaTeX from Equation* |
| Spotlight importer plug‑in | ✅ replaced by Core Spotlight indexing of the library and history |
| Mini document style | ✅ the menu bar Quick Typeset; windows also fold the sidebar, preamble and palettes away |
| LinkBack | ✖ dropped: no current app supports it. Re‑editing works through the embedded metadata instead |
| LaTeXiT Help, white‑text warning, missing‑TeX warning | ✅ Help ▸ TeXsurd Help; warnings shown over the preview |
| App extension (Action extension) and its XPC helpers | ➖ replaced by Services, Quick Typeset and Shortcuts |
| Service key equivalents edited in LaTeXiT's settings | ➖ set in System Settings ▸ Keyboard ▸ Shortcuts ▸ Services (defaults ⇧⌘D, ⇧⌘I, ⇧⌘E) |
| Compact database | ➖ not needed: no Core Data store |
| Sparkle updates | ➖ TeXsurd ▸ Check for Updates, and a daily check, open the download page of a newer version |
| Donation and easter‑egg panels, `.latexitplugin` plug‑ins | ✖ dropped |
| Localisations (de, es, fr, it, ja) | ✖ English only for now |

## What changed

### Speed

Measured on an Apple silicon Mac with TeX Live 2022; pdflatex itself is over 90% of the time.

| | LaTeXiT's approach | TeXsurd |
|---|---|---|
| One equation | 2–3 TeX runs + Ghostscript + `pdfcrop.pl` | **one TeX run, ≈0.26 s** |
| Same preamble again | preamble loaded every time | **precompiled once** (`mylatexformat`), ≈15% faster runs |
| 16 equations (service, re‑typeset library) | one after another, 3.9 s | **in parallel, 0.7 s** |
| Cropping and baseline | Ghostscript `bbox` + Perl | Core Graphics, under 1 ms, exact baseline |

- **One compile instead of two or three.** LaTeXiT compiles a plain page, then a measuring template (or a page that includes the first PDF), then crops with Ghostscript and `pdfcrop.pl`. TeXsurd sets the equation in a box that TeX measures and ships out on a page of known size, so a single run gives the PDF and the **exact baseline**. The plain page is compiled only when the boxed version fails, to report errors against your own lines or to handle content that cannot go in a box (floats).
- **Precompiled preambles.** The first time a preamble is used it is dumped into a format file in the background (`~/Library/Caches/TeXsurd/Formats`), and later pdfLaTeX and LaTeX runs start from it. A stale format (after a TeX Live update) is dropped automatically. XeLaTeX and LuaLaTeX can't dump `fontspec` fonts, so they always load their preamble. Settings ▸ Typesetting can turn this off.
- **Parallel batches.** Typesetting all equations in a text, and re‑typesetting history or library items, runs one TeX process per core.
- **Live preview without waste.** Typing typesets after a short pause and cancels any run still going (its process is stopped); the previous result stays on screen, dimmed, until the new one arrives. A live result joins the history once you stay on it for a few seconds; ⌘T adds it at once.
- **Fast interface.** History and library load in the background at launch; list thumbnails are bitmaps drawn once, not PDFs redrawn while scrolling; the preview image is made once per result; Spotlight indexing happens in the background; each window's model is made once (not on every SwiftUI rebuild).
- **No Ghostscript or Perl for normal use.** Only EPS and outlined‑font PDF need Ghostscript, and MathML the bundled LaTeXMathML Perl script. SVG falls back to TeX Live's `dvisvgm` when `pdf2svg`/`pdftocairo` aren't installed.

### Other changes

- **Errors point at the right line** in the preamble or body, including a missing package (shown at its `\usepackage`).
- **Valid PDFs.** LaTeXiT's extra metadata object is appended as a proper incremental update.
- **Sharp bitmaps.** PNG/TIFF/JPEG at a chosen resolution (144 dpi by default, LaTeXiT used 72) with DPI metadata, so they keep their size.
- Shortcuts actions instead of Automator, Core Spotlight instead of an importer plug‑in, automatic dark‑mode syntax colours, an installation check in Settings ▸ Typesetting.
