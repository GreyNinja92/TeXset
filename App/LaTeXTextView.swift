import SwiftUI
import AppKit
import TeXsurdCore

/// A LaTeX editor: syntax colouring, line numbers, error lines, completion of `\commands`,
/// text shortcuts, tab-as-spaces, and drops of equations.
struct LaTeXTextView: NSViewRepresentable {
    @Binding var text: String
    var errorLines: Set<Int> = []
    var lineNumberOffset = 0
    var placeholder = ""
    var onTextView: (NSTextView) -> Void = { _ in }
    var onDropEquations: ([Equation]) -> Void = { _ in }
    var onCommandReturn: () -> Void = {}
    var onChange: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> EditorContainer {
        let textView = EquationTextView(usingTextLayoutManager: false)
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.registerForDraggedTypes([.equations, .fileURL, .pdf, .color])
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.setAccessibilityLabel(placeholder)

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let size = scrollView.contentSize
        textView.frame = NSRect(origin: .zero, size: size)
        textView.minSize = NSSize(width: 0, height: size.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: size.width, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.borderType = .noBorder
        let container = EditorContainer(scrollView: scrollView, gutter: LineNumberGutter(textView: textView))

        textView.string = text
        context.coordinator.textView = textView
        context.coordinator.applyPreferences()
        context.coordinator.highlight()
        onTextView(textView)
        return container
    }

    func updateNSView(_ container: EditorContainer, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = coordinator.textView else { return }
        if textView.string != text && !coordinator.isEditing {
            let selection = textView.selectedRanges
            textView.string = text
            textView.selectedRanges = selection.filter { $0.rangeValue.upperBound <= (text as NSString).length }
            coordinator.highlight()
        }
        if coordinator.errorLines != errorLines || coordinator.lineNumberOffset != lineNumberOffset {
            coordinator.errorLines = errorLines
            coordinator.lineNumberOffset = lineNumberOffset
            coordinator.highlight()
            container.gutter.needsDisplay = true
        }
        coordinator.applyPreferences()
        container.showsGutter = Preferences.shared.showLineNumbers
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LaTeXTextView
        weak var textView: NSTextView?
        var errorLines: Set<Int> = []
        var lineNumberOffset = 0
        var isEditing = false
        private var appliedSignature = ""

        init(_ parent: LaTeXTextView) {
            self.parent = parent
            errorLines = parent.errorLines
        }

        func applyPreferences() {
            guard let textView else { return }
            let preferences = Preferences.shared
            let signature = "\(preferences.editorFontName)\(preferences.editorFontSize)\(preferences.spellChecking)\(preferences.syntaxColoring)"
                + "\(preferences.commandColor)\(preferences.mathColor)\(preferences.commentColor)\(preferences.keywordColor)"
                + "\(preferences.customEditorColors)\(preferences.editorTextColor)\(preferences.editorBackgroundColor)"
            guard signature != appliedSignature else { return }
            appliedSignature = signature
            textView.backgroundColor = preferences.customEditorColors ? preferences.editorBackgroundColor.nsColor : .textBackgroundColor
            textView.insertionPointColor = preferences.customEditorColors ? preferences.editorTextColor.nsColor : .textColor
            textView.enclosingScrollView?.backgroundColor = textView.backgroundColor
            textView.font = preferences.editorFont()
            textView.typingAttributes[.font] = preferences.editorFont()
            textView.isContinuousSpellCheckingEnabled = preferences.spellChecking
            highlight()
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            isEditing = true
            parent.text = textView.string
            isEditing = false
            highlight()
            (textView.enclosingScrollView?.superview as? EditorContainer)?.gutter.needsDisplay = true
            parent.onChange()
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
            // Text shortcuts: a typed character becomes text around the selection.
            guard let text, !text.isEmpty else { return true }
            if let shortcut = Preferences.shared.textShortcuts.first(where: { $0.enabled && $0.input == text }) {
                let selected = (textView.string as NSString).substring(with: range)
                let replacement = shortcut.left + selected + shortcut.right
                if textView.shouldChangeText(in: range, replacementString: nil) {
                    textView.textStorage?.replaceCharacters(in: range, with: replacement)
                    textView.didChangeText()
                    let cursor = range.location + (shortcut.left as NSString).length + (selected as NSString).length
                    textView.setSelectedRange(NSRange(location: cursor, length: 0))
                }
                return false
            }
            return true
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertTab(_:)), Preferences.shared.tabInsertsSpaces {
                textView.insertText(String(repeating: " ", count: max(1, Preferences.shared.tabSpaces)), replacementRange: textView.selectedRange())
                return true
            }
            if selector == #selector(NSResponder.insertNewline(_:)), NSEvent.modifierFlags.contains(.command) {
                parent.onCommandReturn()
                return true
            }
            return false
        }

        func textView(_ textView: NSTextView, completions words: [String], forPartialWordRange charRange: NSRange,
                      indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
            let partial = (textView.string as NSString).substring(with: charRange)
            let found = LaTeXKeywords.completions(for: partial, in: AppModel.shared.keywords)
            index?.pointee = -1
            return found.isEmpty ? words : found.map(\.completion)
        }

        /// Colours commands, maths, `\begin`/`\end` and comments, and marks error lines.
        func highlight() {
            guard let textView, let storage = textView.textStorage else { return }
            let preferences = Preferences.shared
            let textColor: NSColor = preferences.customEditorColors ? preferences.editorTextColor.nsColor : .textColor
            let string = storage.string as NSString
            let whole = NSRange(location: 0, length: string.length)
            storage.beginEditing()
            storage.setAttributes([.font: preferences.editorFont(), .foregroundColor: textColor], range: whole)
            if preferences.syntaxColoring {
                func color(_ pattern: String, _ color: NSColor, options: NSRegularExpression.Options = []) {
                    guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
                    for match in regex.matches(in: storage.string, range: whole) {
                        storage.addAttribute(.foregroundColor, value: color, range: match.range)
                    }
                }
                color(#"(?<!\\)\$\$.+?(?<!\\)\$\$|(?<!\\)\$[^$]+?(?<!\\)\$|\\\[.+?\\\]"#, preferences.mathColor.adapted, options: [.dotMatchesLineSeparators])
                color(#"\\[A-Za-z@]+\*?|\\."#, preferences.commandColor.adapted)
                color(#"\\(begin|end)\{[^}]*\}|\\(documentclass|usepackage)\b"#, preferences.keywordColor.adapted)
                color(#"(?<!\\)%.*$"#, preferences.commentColor.adapted, options: [.anchorsMatchLines])
            }
            if !errorLines.isEmpty {
                var line = 1, location = 0
                while location < string.length {
                    let range = string.lineRange(for: NSRange(location: location, length: 0))
                    if errorLines.contains(line) {
                        storage.addAttribute(.backgroundColor, value: NSColor.systemRed.withAlphaComponent(0.18), range: range)
                    }
                    location = NSMaxRange(range); line += 1
                }
            }
            storage.endEditing()
            textView.typingAttributes = [.font: preferences.editorFont(), .foregroundColor: textColor]
        }
    }
}

private extension RGBAColor {
    /// A syntax colour, lightened in dark mode so it stays readable.
    var adapted: NSColor {
        NSColor(name: nil) { appearance in
            let base = NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
            guard appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else { return base }
            return base.blended(withFraction: 0.35, of: .white) ?? base
        }
    }
}

/// The text view: completion starts at a backslash, and equations can be dropped on it.
final class EquationTextView: NSTextView {
    weak var coordinator: LaTeXTextView.Coordinator?

    override var rangeForUserCompletion: NSRange {
        let range = super.rangeForUserCompletion
        let string = self.string as NSString
        guard range.location != NSNotFound else { return range }
        var start = range.location
        // Include the backslash, or an environment name after \begin{.
        if start > 0 && string.character(at: start - 1) == 0x5C { start -= 1 }
        return NSRange(location: start, length: NSMaxRange(range) - start)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        if Preferences.shared.autocompleteOnBackslash, let text = string as? String, text == "\\" {
            DispatchQueue.main.async { [weak self] in self?.complete(nil) }
        }
    }

    override func complete(_ sender: Any?) {
        // A backslash alone is not a word for AppKit; offer all completions after it.
        let selection = selectedRange()
        if selection.location > 0, (self.string as NSString).character(at: selection.location - 1) == 0x5C {
            super.complete(sender)
            return
        }
        super.complete(sender)
    }

    /// As in LaTeXiT: a dropped colour inserts `\color[rgb]{…}`, and a dropped equation inserts its
    /// LaTeX where it is dropped (dropping on the preview opens the whole equation instead).
    // NSTextView resets its registered types itself, and refuses drags it has no text for.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.equations, .fileURL, .pdf, .color]
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let own = ownOperation(sender)
        return own.isEmpty ? super.draggingEntered(sender) : own
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let own = ownOperation(sender)
        return own.isEmpty ? super.draggingUpdated(sender) : own
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        ownOperation(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    /// How to take a drag that `performDragOperation` handles itself, or nothing for any other.
    private func ownOperation(_ sender: NSDraggingInfo) -> NSDragOperation {
        let types = sender.draggingPasteboard.types ?? []
        // Files that hold no equation are left to NSTextView, which inserts their path.
        guard isEditable, types.contains(.equations) || types.contains(.color) || (types.contains(.fileURL)
            && !MainActor.assumeIsolated({ Pasteboard.equations(from: sender.draggingPasteboard) }).isEmpty) else { return [] }
        let offered = sender.draggingSourceOperationMask
        return offered.contains(.copy) ? .copy : offered.intersection([.generic, .move])
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        if let color = NSColor(from: pasteboard)?.usingColorSpace(.sRGB) {
            let command = String(format: "\\color[rgb]{%.3f,%.3f,%.3f}", color.redComponent, color.greenComponent, color.blueComponent)
            insertAtDropPoint(command, sender)
            return true
        }
        if pasteboard.types?.contains(.equations) == true || pasteboard.types?.contains(.fileURL) == true {
            let equations = MainActor.assumeIsolated { Pasteboard.equations(from: pasteboard) }
            if !equations.isEmpty {
                insertAtDropPoint(equations.map(\.source).joined(separator: "\n"), sender)
                return true
            }
        }
        return super.performDragOperation(sender)
    }

    private func insertAtDropPoint(_ text: String, _ sender: NSDraggingInfo) {
        let point = convert(sender.draggingLocation, from: nil)
        let index = characterIndexForInsertion(at: point)
        let range = NSRange(location: min(index, (string as NSString).length), length: 0)
        if shouldChangeText(in: range, replacementString: text) {
            replaceCharacters(in: range, with: text)
            didChangeText()
            setSelectedRange(NSRange(location: range.location, length: (text as NSString).length))
        }
        window?.makeFirstResponder(self)
    }
}

/// The editor with a line-number gutter beside its scroll view. (An `NSRulerView` overlays the
/// text on recent macOS versions, so the numbers are drawn in a separate view.)
final class EditorContainer: NSView {
    let scrollView: NSScrollView
    let gutter: LineNumberGutter
    var showsGutter = true { didSet { if showsGutter != oldValue { gutter.isHidden = !showsGutter; needsLayout = true } } }

    init(scrollView: NSScrollView, gutter: LineNumberGutter) {
        self.scrollView = scrollView
        self.gutter = gutter
        super.init(frame: .zero)
        addSubview(gutter)
        addSubview(scrollView)
        showsGutter = Preferences.shared.showLineNumbers
        gutter.isHidden = !showsGutter
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak gutter] _ in
            MainActor.assumeIsolated { gutter?.needsDisplay = true }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width: CGFloat = showsGutter ? 36 : 0
        gutter.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scrollView.frame = NSRect(x: width, y: 0, width: max(bounds.width - width, 0), height: bounds.height)
        gutter.needsDisplay = true
    }
}

/// Line numbers for the text view, red where LaTeX reported an error.
final class LineNumberGutter: NSView {
    weak var textView: NSTextView?

    init(textView: NSTextView) {
        self.textView = textView
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        guard let textView, let layoutManager = textView.layoutManager,
              let clip = textView.enclosingScrollView?.contentView else { return }
        let coordinator = (textView as? EquationTextView)?.coordinator
        let offset = MainActor.assumeIsolated { coordinator?.lineNumberOffset ?? 0 }
        let errors = MainActor.assumeIsolated { coordinator?.errorLines ?? [] }
        let string = textView.string as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let visible = clip.bounds
        let inset = textView.textContainerInset.height
        let lineHeight = layoutManager.defaultLineHeight(for: textView.font ?? font)
        func draw(_ number: Int, top: CGFloat) {
            let y = top + inset - visible.minY
            guard y > -lineHeight, y < bounds.height + lineHeight else { return }
            let color: NSColor = errors.contains(number) ? .systemRed : .tertiaryLabelColor
            let label = NSAttributedString(string: "\(number + offset)", attributes: [.font: font, .foregroundColor: color])
            let size = label.size()
            label.draw(at: NSPoint(x: bounds.width - size.width - 6, y: y + (lineHeight - size.height) / 2))
        }
        if string.length == 0 { draw(1, top: 0); return }
        var line = 1
        var location = 0
        while location < string.length {
            let lineRange = string.lineRange(for: NSRange(location: location, length: 0))
            let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: lineRange.location, length: 0), actualCharacterRange: nil)
            let rect = layoutManager.lineFragmentRect(forGlyphAt: min(glyphs.location, max(layoutManager.numberOfGlyphs - 1, 0)), effectiveRange: nil)
            draw(line, top: rect.minY)
            location = NSMaxRange(lineRange)
            line += 1
        }
        if string.hasSuffix("\n") { draw(line, top: layoutManager.extraLineFragmentRect.minY) }
    }
}
