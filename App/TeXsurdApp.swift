import SwiftUI
import TeXsurdCore
import UniformTypeIdentifiers

@main
struct TeXsurdApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("Equation", for: EditorSeed.self) { $seed in
            EquationWindow(seed: seed)
                .modifier(WindowOpenerRegistration())
        } defaultValue: {
            .blank
        }
        .defaultSize(width: 980, height: 640)
        .commands { AppCommands() }

        Settings { SettingsView() }

        Window("TeXsurd Help", id: "help") { HelpView() }
            .defaultSize(width: 620, height: 640)

        MenuBarExtra("Quick Typeset", systemImage: "function", isInserted: Binding(
            get: { Preferences.shared.showMenuBarExtra }, set: { Preferences.shared.showMenuBarExtra = $0 })) {
            QuickTypesetView()
        }
        .menuBarExtraStyle(.window)
    }
}

/// Keeps SwiftUI's `openWindow` for the app delegate and services, which open windows too.
struct WindowOpenerRegistration: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear {
            AppDelegate.openWindow = { seed in openWindow(value: seed) }
            AppDelegate.flushPendingOpens()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var openWindow: ((EditorSeed) -> Void)?
    @MainActor static var pending: [EditorSeed] = []

    @MainActor static func open(_ seed: EditorSeed) {
        if let openWindow { openWindow(seed) } else { pending.append(seed) }
    }

    @MainActor static func flushPendingOpens() {
        let seeds = pending
        pending.removeAll()
        seeds.forEach { openWindow?($0) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            NSApp.servicesProvider = ServiceProvider.shared
            NSUpdateDynamicServices()
            _ = AppModel.shared
        }
        #if DEBUG
        DebugHooks.install()
        #endif
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        #if DEBUG
        // Test launches ask for a check themselves.
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-Debug") }) { return }
        #endif
        MainActor.assumeIsolated { Updater.shared.checkIfDue() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        #if DEBUG
        // Test launch arguments are not files to open.
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-Debug") }) { return }
        #endif
        MainActor.assumeIsolated {
            for url in urls {
                if url.pathExtension == "latexpalette" {
                    try? AppModel.shared.installPalette(url)
                } else if ["latexlib", "latexhist"].contains(url.pathExtension) {
                    let summary = AppModel.shared.importFromLaTeXiT(history: url.pathExtension == "latexhist" ? url : nil,
                                                                    library: url.pathExtension == "latexlib" ? url : nil, settings: false)
                    AppModel.shared.activeEditor?.message = summary
                } else if url.pathExtension == "eqlib" {
                    try? AppModel.shared.openLibrary(at: url)
                } else if let editor = AppModel.shared.activeEditor, editor.body.isEmpty, editor.equation == nil {
                    editor.open(url)
                } else {
                    AppDelegate.open(.file(url))
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct AppCommands: Commands {
    @FocusedValue(\.editor) private var editor
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Task { await Updater.shared.check(userInitiated: true) } }
        }
        CommandGroup(after: .newItem) {
            Button("New from Clipboard") { newFromClipboard() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Open…") { open(synchronize: false) }
                .keyboardShortcut("o")
            Button("Open and Synchronize…") { open(synchronize: true) }
                .help("Open a .tex file and keep it in step with the window")
            if let editor, editor.syncURL != nil {
                Button("Stop Synchronizing") { editor.stopSync() }
            }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Export…") { if let editor { ExportPanel.run(for: editor) } }
                .keyboardShortcut("s")
                .disabled(editor?.equation == nil)
            Button("Export Again") { editor?.exportAgain() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(editor?.equation == nil || editor?.fileURL == nil)
        }
        CommandGroup(after: .pasteboard) {
            Button("Paste Equation") {
                guard let editor else { return }
                if let equation = Pasteboard.equations(from: .general).first { editor.load(equation) }
                else { editor.message = "The clipboard has no equation made by TeXsurd or LaTeXiT." }
            }
            .keyboardShortcut("v", modifiers: [.command, .option])
            .help("Opens the equation on the clipboard in this window")
            Menu("Copy Equation As") {
                ForEach(ExportFormat.allCases) { format in
                    Button(format.title) { editor?.copy(format) }
                }
            }
            .disabled(editor?.equation == nil)
        }
        CommandMenu("Equation") {
            Button("Typeset") { editor?.typeset() }
                .keyboardShortcut("t")
            Button("Typeset and Copy") {
                guard let editor else { return }
                editor.typeset { _ in editor.copy(Preferences.shared.dragFormat) }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .help("Typesets, then copies the result in the drag and copy format")
            Button("Typeset and Export Again") {
                guard let editor else { return }
                editor.typeset { _ in editor.exportAgain() }
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
            .disabled(editor?.fileURL == nil)
            Divider()
            Button("Show or Hide Preamble") { NotificationCenter.default.post(name: .togglePreamble, object: editor) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Menu("Mode") {
                let shortcuts: [LaTeXMode: KeyEquivalent] = [.auto: "0", .align: "1", .display: "2", .inline: "3", .text: "4"]
                ForEach(LaTeXMode.editorModes) { mode in
                    Toggle(mode.title, isOn: Binding(get: { editor?.mode == mode }, set: { _ in editor?.mode = mode }))
                        .keyboardShortcut(shortcuts[mode] ?? "0", modifiers: [.command, .control])
                }
            }
            Menu("Size") {
                Button("Bigger") { editor?.pointSize += 2 }.keyboardShortcut("=", modifiers: [.command, .control])
                Button("Smaller") { if let editor, editor.pointSize > 3 { editor.pointSize -= 2 } }
                    .keyboardShortcut("-", modifiers: [.command, .control])
            }
            Divider()
            Button("Add to Library") { if let equation = editor?.equation { _ = AppModel.shared.addToLibrary([equation]) } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(editor?.equation == nil)
            Toggle("Show Baseline", isOn: Binding(get: { Preferences.shared.showBaseline }, set: { Preferences.shared.showBaseline = $0 }))
            Button("Show Log") { NotificationCenter.default.post(name: .showLog, object: editor) }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Divider()
            Button("Clear") { editor?.reset() }
        }
        CommandGroup(replacing: .help) {
            Button("TeXsurd Help") { openWindow(id: "help") }
                .keyboardShortcut("?", modifiers: .command)
            Button("LaTeX Mathematics Reference…") {
                NSWorkspace.shared.open(URL(string: "https://en.wikibooks.org/wiki/LaTeX/Mathematics")!)
            }
        }
        CommandMenu("Format") {
            Button("Comment") { editor?.transformSelection(LaTeXText.comment) }
                .keyboardShortcut("/")
            Button("Uncomment") { editor?.transformSelection(LaTeXText.uncomment) }
                .keyboardShortcut("/", modifiers: [.command, .option])
            Menu("Alignment") {
                ForEach(LaTeXText.Alignment.allCases, id: \.self) { alignment in
                    Button(alignment.rawValue.capitalized) { editor?.transformSelection { LaTeXText.align($0, alignment) } }
                }
            }
            Divider()
            Button("Bigger Text") { Preferences.shared.editorFontSize = min(36, Preferences.shared.editorFontSize + 1) }
                .keyboardShortcut("+")
            Button("Smaller Text") { Preferences.shared.editorFontSize = max(8, Preferences.shared.editorFontSize - 1) }
                .keyboardShortcut("-")
        }
        CommandGroup(after: .sidebar) {
            Button("Show History") { NotificationCenter.default.post(name: .showSidebarTab, object: SidebarTab.history) }
                .keyboardShortcut("h", modifiers: [.command, .option])
            Button("Show Library") { NotificationCenter.default.post(name: .showSidebarTab, object: SidebarTab.library) }
                .keyboardShortcut("b", modifiers: [.command, .option])
            Toggle("Pause History", isOn: Binding(get: { Preferences.shared.historyPaused }, set: { Preferences.shared.historyPaused = $0 }))
                .help("While paused, nothing new is added to the history")
            Button("Show or Hide Palettes") { NotificationCenter.default.post(name: .togglePalettes, object: editor) }
                .keyboardShortcut("p", modifiers: [.command, .option])
        }
    }

    func open(synchronize: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = !synchronize
        panel.allowedContentTypes = synchronize ? [.tex, .plainText]
            : [.pdf, .png, .tiff, .jpeg, .svg, .html, .tex, .plainText, .latexPalette]
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if synchronize {
                if let editor, editor.body.isEmpty { editor.startSync(url, load: true) } else {
                    let model = AppModel.shared
                    openWindow(value: EditorSeed.blank)
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        model.activeEditor?.startSync(url, load: true)
                    }
                }
            } else if url.pathExtension == "latexpalette" {
                try? AppModel.shared.installPalette(url)
            } else if let editor, editor.body.isEmpty, editor.equation == nil {
                editor.open(url)
            } else {
                openWindow(value: EditorSeed.file(url))
            }
        }
    }

    func newFromClipboard() {
        let pasteboard = NSPasteboard.general
        if let equation = Pasteboard.equations(from: pasteboard).first {
            openWindow(value: EditorSeed.equation(equation))
        } else if let text = pasteboard.string(forType: .string) {
            var equation = Equation(preamble: Preferences.shared.documentPreamble.value, source: text,
                                    mode: Preferences.shared.defaultMode, pointSize: Preferences.shared.defaultPointSize)
            equation.color = Preferences.shared.defaultColor
            openWindow(value: EditorSeed.equation(equation))
        }
    }

}

#if DEBUG
/// Test hooks driven by launch arguments, for checking the UI without the screen.
@MainActor
enum DebugHooks {
    static func install() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-DebugClearSpotlight") { Spotlight.removeAll() }
        if arguments.contains("-DebugUpdateCheck") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                await Updater.shared.check(userInitiated: true)
            }
        }
        if let index = arguments.firstIndex(of: "-DebugBody"), index + 1 < arguments.count {
            let body = arguments[index + 1]
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if let editor = AppModel.shared.activeEditor {
                    editor.body = body
                    if arguments.contains("-DebugTypeset") { editor.typeset(addToHistory: arguments.contains("-DebugHistory")) }
                    if let tab = arguments.firstIndex(of: "-DebugTab").map({ arguments[$0 + 1] }) {
                        NotificationCenter.default.post(name: .showSidebarTab, object: SidebarTab(rawValue: tab))
                    }
                    if arguments.contains("-DebugSettings") { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
                    if arguments.contains("-DebugLibrary") {
                        _ = AppModel.shared.addToLibrary(AppModel.shared.history.entries.prefix(2).map(\.equation))
                    }
                    if arguments.contains("-DebugPalettes") { NotificationCenter.default.post(name: .togglePalettes, object: editor) }
                }
            }
        }
        if let index = arguments.firstIndex(of: "-DebugDropTarget"), index + 1 < arguments.count {
            let folder = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard let window = AppModel.shared.activeEditor?.bodyTextView?.window else { return }
                // Outside SwiftUI's content, whose own drop areas would catch the drop.
                let strip = NSTitlebarAccessoryViewController()
                strip.layoutAttribute = .bottom
                strip.view = DebugDropView(folder: folder, frame: NSRect(x: 0, y: 0, width: 400, height: 60))
                window.addTitlebarAccessoryViewController(strip)
            }
        }
        if arguments.contains("-DebugSeed") {
            // Three history entries, and a library folder with two of them beside a third.
            Task {
                try? await Task.sleep(for: .seconds(1))
                let model = AppModel.shared
                let requests = ["a+b", "c+d", "e+f"].map {
                    TypesetRequest(preamble: SourceBuilder.defaultPreamble, body: $0, mode: .display, pointSize: 24)
                }
                let equations = zip(requests, await Typesetter.shared.typesetAll(requests)).compactMap { $1?.equation(for: $0) }
                guard equations.count == 3 else { return }
                equations.forEach { model.addToHistory($0) }
                model.updateLibrary {
                    $0.insert([.folder("Folder", children: [.equation(equations[0]), .equation(equations[1], name: "Second")]),
                               .equation(equations[2], name: "Third")], into: nil)
                }
            }
        }
        if let index = arguments.firstIndex(of: "-DebugDragFiles"), index + 1 < arguments.count {
            let folder = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard var equation = AppModel.shared.activeEditor?.equation else { return }
                for title in ["", "Eq. 2.1 a/b"] {
                    equation.title = title
                    for format in ExportFormat.allCases where title.isEmpty || format == .pdf {
                        let provider = Pasteboard.itemProvider(for: [equation], format: format, includeText: true)
                        // What the Finder does: contents and extension from the first type.
                        guard let first = provider.registeredTypeIdentifiers.first else { continue }
                        let ext = UTType(first)?.preferredFilenameExtension ?? "NONE"
                        let target = folder.appendingPathComponent("\(format)").appendingPathComponent("\(provider.suggestedName ?? "nil").\(ext)")
                        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                            _ = provider.loadFileRepresentation(forTypeIdentifier: first) { url, error in
                                if let url { try? FileManager.default.copyItem(at: url, to: target) }
                                else { try? Data("\(String(describing: error))".utf8).write(to: target.appendingPathExtension("ERROR")) }
                                done.resume()
                            }
                        }
                    }
                }
            }
        }
        if let index = arguments.firstIndex(of: "-DebugSettingsTabs"), index + 1 < arguments.count {
            let path = arguments[index + 1]
            let tabs: [(String, AnyView)] = [("general", AnyView(GeneralSettings())), ("editor", AnyView(EditorSettings())),
                ("templates", AnyView(TemplateSettings())), ("typesetting", AnyView(TypesettingSettings())),
                ("export", AnyView(ExportSettings())), ("library", AnyView(LibrarySettings())),
                ("services", AnyView(ServiceSettings())), ("advanced", AnyView(AdvancedSettings()))]
            Task {
                for (name, view) in tabs {
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = NSHostingView(rootView: view.frame(width: 680, height: 540))
                    window.orderFront(nil)
                    try? await Task.sleep(for: .seconds(1))
                    if let content = window.contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                        content.cacheDisplay(in: content.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(path)-\(name).png"))
                    }
                    window.close()
                }
            }
        }
        if let index = arguments.firstIndex(of: "-DebugSnapshot"), index + 1 < arguments.count {
            let path = arguments[index + 1]
            Task {
                try? await Task.sleep(for: .seconds(4))
                if let tv = AppModel.shared.activeEditor?.bodyTextView {
                    let attrs = tv.textStorage.map { $0.length > 0 ? $0.attributes(at: 0, effectiveRange: nil) : [:] } ?? [:]
                    FileHandle.standardError.write(Data("TV frame=\(tv.frame) string=\(tv.string) container=\(String(describing: tv.textContainer?.size)) clip=\(String(describing: tv.enclosingScrollView?.contentView.bounds)) attrs=\(attrs) hidden=\(tv.isHidden) alpha=\(tv.alphaValue) usedRect=\(String(describing: tv.layoutManager.map { $0.usedRect(for: tv.textContainer!) }))\n".utf8))
                }
                for (number, window) in NSApp.windows.filter({ $0.isVisible }).enumerated() {
                    guard let view = window.contentView?.superview ?? window.contentView,
                          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "-\(number).png"))
                }
            }
        }
    }
}

/// Receives dropped files as the Finder does, to check their names and contents.
final class DebugDropView: NSView {
    let folder: URL
    init(folder: URL, frame: NSRect) {
        self.folder = folder
        super.init(frame: frame)
        registerForDraggedTypes(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) { NSColor.systemOrange.setFill(); bounds.fill() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let receivers = sender.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { url, error in
                FileHandle.standardError.write(Data("received \(url.lastPathComponent) \(String(describing: error))\n".utf8))
            }
        }
        for item in sender.draggingPasteboard.pasteboardItems ?? [] {
            let types = item.types.map(\.rawValue).filter { !$0.hasPrefix("dyn") }
            FileHandle.standardError.write(Data("item \(types)\n".utf8))
        }
        FileHandle.standardError.write(Data("receivers \(receivers.count)\n".utf8))
        return !receivers.isEmpty
    }
}
#endif
