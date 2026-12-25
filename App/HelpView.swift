import SwiftUI

/// A short guide to TeXsurd (LaTeXiT's help book, condensed).
struct HelpView: View {
    struct Topic: Identifiable {
        let id = UUID()
        let title: String
        let symbol: String
        let text: String
    }

    let topics: [Topic] = [
        Topic(title: "Typesetting", symbol: "function", text: """
        Type LaTeX in the editor. With **Live** on, it is typeset as you type; **⌘T** (or **⌘↩** in the editor) typesets at once and adds the result to the history.
        The mode wraps the body: **Auto** picks one for you, **Align** uses `align*`, **Display** `\\[…\\]`, **Inline** `$…$`, **Text** typesets the body as it is. **⌃⌘0–4** switch modes.
        The preamble is folded into a header above the editor (**⇧⌘P** opens it). Errors appear over the preview; click one to select its line.
        """),
        Topic(title: "Using the result", symbol: "hand.draw", text: """
        Drag the equation from the preview into any app, or into the Finder to make a file. The chip under the preview chooses the format (PDF, PNG, SVG, MathML, LaTeX text…), which **Copy** and **⇧⌘T** (Typeset and Copy) also use.
        **⌘S** exports to a file with options for the format; **⌥⌘S** writes the same file again, and **⌥⌘T** typesets and writes it again.
        Every export keeps its LaTeX inside, so you can drop it back on the preview — or paste it with **⌥⌘V** — to edit it again, in TeXsurd or LaTeXiT.
        """),
        Topic(title: "History and library", symbol: "books.vertical", text: """
        Every equation you typeset is kept in the history (**⌥⌘H**); pause it from the View menu, or in Settings keep only equations you actually use. The library (**⌥⌘B**) holds equations in folders, with comments.
        Double-click an item to open it here; **Open Linked** keeps the library item updated as you typeset. Items can be dragged out, copied, pasted, exported (as files, LaTeX source or LaTeXiT's property list) and typeset again with current settings. Undo works for deletions and moves.
        Import a `.tex` document into the library to pick out all its equations.
        """),
        Topic(title: "In other apps", symbol: "wand.and.stars", text: """
        Select LaTeX in any app and choose **Services ▸ TeXsurd**: typeset it in place (as display, inline, text or align), or onto the clipboard. **Typeset Equations in Text** typesets every `$…$`, `\\[…\\]` and align in a rich text selection, on the text baseline and at the text's size and colour; **Turn Equations Back into LaTeX** reverses it.
        **Quick Typeset** in the menu bar typesets without opening a window. Shortcuts has **Typeset LaTeX** and **Get LaTeX from Equation** actions.
        """),
        Topic(title: "Palettes", symbol: "square.grid.3x3", text: """
        **⌥⌘P** shows symbol palettes. Click a symbol to insert it; select text first to put it inside the symbol. Packages a symbol needs are added to the preamble. LaTeXiT's `.latexpalette` files can be installed in Settings ▸ Advanced.
        """),
        Topic(title: "Settings worth knowing", symbol: "gearshape", text: """
        **Typesetting**: engines (pdfLaTeX, XeLaTeX, LuaLaTeX, LaTeX + dvipdf), program paths, scripts run before and after LaTeX, margins and extra files. Preambles are precompiled for speed.
        **Templates**: preambles and body templates for new windows and for services.
        **Advanced**: keep a `.tex` file in sync with a window (also for every new window), and scripts run when it is read or written.
        """),
        Topic(title: "Coming from LaTeXiT", symbol: "arrow.triangle.2.circlepath", text: """
        On first launch TeXsurd offers to import LaTeXiT's history, library and settings; Settings ▸ General can do it again. LaTeXiT's own files are never changed.
        """),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading) {
                        Text("TeXsurd").font(.largeTitle.weight(.semibold))
                        Text("LaTeX equations for any app").foregroundStyle(.secondary)
                    }
                }
                ForEach(topics) { topic in
                    VStack(alignment: .leading, spacing: 8) {
                        Label(topic.title, systemImage: topic.symbol).font(.title3.weight(.semibold))
                        ForEach(topic.text.components(separatedBy: "\n"), id: \.self) { paragraph in
                            Text((try? AttributedString(markdown: paragraph)) ?? AttributedString(paragraph))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .textSelection(.enabled)
    }
}
