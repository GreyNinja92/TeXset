import SwiftUI
import TeXsurdCore
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            EditorSettings().tabItem { Label("Editor", systemImage: "character.cursor.ibeam") }
            TemplateSettings().tabItem { Label("Templates", systemImage: "doc.text") }
            TypesettingSettings().tabItem { Label("Typesetting", systemImage: "hammer") }
            ExportSettings().tabItem { Label("Export", systemImage: "square.and.arrow.up") }
            LibrarySettings().tabItem { Label("Library", systemImage: "books.vertical") }
            ServiceSettings().tabItem { Label("Services", systemImage: "wand.and.stars") }
            AdvancedSettings().tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
        }
        .frame(width: 680, height: 540)
    }
}

struct GeneralSettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var importMessage: String?

    var body: some View {
        Form {
            Section("New Equations") {
                Picker("Mode", selection: $preferences.defaultMode) {
                    ForEach(LaTeXMode.editorModes) { Text($0.title).tag($0) }
                }
                LabeledContent("Size") {
                    HStack {
                        TextField("Size", value: $preferences.defaultPointSize, format: .number).frame(width: 60).labelsHidden()
                        Text("pt").foregroundStyle(.secondary)
                    }
                }
                ColorPicker("Text colour", selection: $preferences.defaultColor.color, supportsOpacity: false)
            }
            Section("Preview") {
                ColorPicker("Background", selection: $preferences.previewBackground.color, supportsOpacity: true)
                Toggle("Switch to a contrasting background when the text colour is too close", isOn: $preferences.automaticHighContrast)
                Toggle("Shrink large equations to fit", isOn: $preferences.doNotClipPreview)
                Toggle("Show the baseline", isOn: $preferences.showBaseline)
                Toggle("Typeset while typing", isOn: $preferences.typesetWhileTyping)
                    .help("Typesets as you pause; a result joins the history once you stay on it for a few seconds")
                Toggle("Quick Typeset in the menu bar", isOn: $preferences.showMenuBarExtra)
                Toggle("Compact controls under the editor", isOn: $preferences.compactControlBar)
                    .help("Off: the mode as a segmented control and titled Live and Typeset buttons, when the window is wide enough")
            }
            Section("Updates") {
                Toggle("Check for updates once a day", isOn: $preferences.checksForUpdates)
                    .help("Asks GitHub for the latest version number; nothing is installed by itself")
            }
            Section("LaTeXiT") {
                LabeledContent("Import") {
                    Button("Import History, Library and Settings…") { importMessage = AppModel.shared.importFromLaTeXiT() }
                }
                if let importMessage { Text(importMessage).font(.callout).foregroundStyle(.secondary) }
                Text("Equations made in LaTeXiT open here, and equations made here open in LaTeXiT: both read the same metadata.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct EditorSettings: View {
    @Bindable private var preferences = Preferences.shared
    /// Fixed-pitch font families, found once.
    static let monospacedFamilies: [String] = NSFontManager.shared.availableFontFamilies.filter { family in
        NSFontManager.shared.availableMembers(ofFontFamily: family)?.first.flatMap { $0.first as? String }
            .flatMap { NSFont(name: $0, size: 12) }?.isFixedPitch == true
    }
    @State private var selectedShortcut: UUID?

    var body: some View {
        Form {
            Section("Text") {
                Picker("Font", selection: $preferences.editorFontName) {
                    Text("SF Mono").tag("SF Mono")
                    ForEach(Self.monospacedFamilies, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("Size") {
                    Stepper("\(Int(preferences.editorFontSize)) pt", value: $preferences.editorFontSize, in: 8...36)
                }
                Toggle("Line numbers", isOn: $preferences.showLineNumbers)
                Toggle("Check spelling while typing", isOn: $preferences.spellChecking)
                Toggle("Tab key inserts spaces", isOn: $preferences.tabInsertsSpaces)
                if preferences.tabInsertsSpaces {
                    Stepper("Spaces per tab: \(preferences.tabSpaces)", value: $preferences.tabSpaces, in: 1...8)
                }
                Toggle("Suggest commands after a backslash", isOn: $preferences.autocompleteOnBackslash)
                    .help("Press Esc or F5 for suggestions at any time")
            }
            Section("Syntax Colouring") {
                Toggle("Colour LaTeX syntax", isOn: $preferences.syntaxColoring)
                Toggle("Custom text and background colours", isOn: $preferences.customEditorColors)
                if preferences.customEditorColors {
                    ColorPicker("Text", selection: $preferences.editorTextColor.color, supportsOpacity: false)
                    ColorPicker("Background", selection: $preferences.editorBackgroundColor.color, supportsOpacity: false)
                }
                ColorPicker("Commands", selection: $preferences.commandColor.color, supportsOpacity: false)
                ColorPicker("Maths", selection: $preferences.mathColor.color, supportsOpacity: false)
                ColorPicker("Environments and packages", selection: $preferences.keywordColor.color, supportsOpacity: false)
                ColorPicker("Comments", selection: $preferences.commentColor.color, supportsOpacity: false)
                Text("Colours are lightened automatically in Dark Mode.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Table($preferences.textShortcuts, selection: $selectedShortcut) {
                    TableColumn("On") { $shortcut in Toggle("On", isOn: $shortcut.enabled).labelsHidden() }.width(28)
                    TableColumn("Typed") { $shortcut in TextField("Typed", text: $shortcut.input).labelsHidden() }.width(60)
                    TableColumn("Before selection") { $shortcut in TextField("Before", text: $shortcut.left).labelsHidden() }
                    TableColumn("After selection") { $shortcut in TextField("After", text: $shortcut.right).labelsHidden() }
                }
                .frame(height: 120)
                AddRemoveButtons {
                    preferences.textShortcuts.append(TextShortcut(input: "", left: "", right: ""))
                } remove: {
                    preferences.textShortcuts.removeAll { $0.id == selectedShortcut }
                }
            } header: {
                Text("Text Shortcuts")
            } footer: {
                Text("Typing a shortcut’s character puts the text before and after the selection instead.").font(.caption)
            }
        }
        .formStyle(.grouped)
    }
}

struct AddRemoveButtons: View {
    var add: () -> Void
    var remove: () -> Void
    var body: some View {
        HStack(spacing: 4) {
            Button(action: add) { Image(systemName: "plus") }.accessibilityLabel("Add")
            Button(action: remove) { Image(systemName: "minus") }.accessibilityLabel("Remove")
        }
        .buttonStyle(.borderless)
    }
}

struct TemplateSettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var preambleID: UUID?
    @State private var templateID: UUID?

    var body: some View {
        Form {
            Section("Preambles") {
                HStack(alignment: .top) {
                    VStack(spacing: 4) {
                        List(selection: $preambleID) {
                            ForEach($preferences.preambles) { $preamble in
                                TextField("Name", text: $preamble.name).tag(preamble.id)
                            }
                        }
                        .frame(width: 170, height: 150)
                        AddRemoveButtons {
                            let new = Preamble(name: "New Preamble", value: SourceBuilder.defaultPreamble)
                            preferences.preambles.append(new); preambleID = new.id
                        } remove: {
                            if preferences.preambles.count > 1 { preferences.preambles.removeAll { $0.id == preambleID } }
                        }
                    }
                    if let index = preferences.preambles.firstIndex(where: { $0.id == preambleID }) {
                        LaTeXTextView(text: $preferences.preambles[index].value).frame(height: 175)
                            .id(preferences.preambles[index].id)
                    } else {
                        Text("Select a preamble to edit it.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 175)
                    }
                }
                Picker("For new equations", selection: Binding(get: { preferences.documentPreamble.id },
                                                               set: { preferences.documentPreambleID = $0 })) {
                    ForEach(preferences.preambles) { Text($0.name).tag($0.id) }
                }
                Picker("For services", selection: $preferences.servicePreambleID) {
                    Text("Same as new equations").tag(UUID?.none)
                    ForEach(preferences.preambles) { Text($0.name).tag(Optional($0.id)) }
                }
                Button("Apply to Open Windows") {
                    let value = preferences.documentPreamble.value
                    NotificationCenter.default.post(name: .applyPreambleToOpenWindows, object: value)
                }
                .help("Replaces the preamble of every open equation window with the one for new equations")
            }
            Section("Body Templates") {
                HStack(alignment: .top) {
                    VStack(spacing: 4) {
                        List(selection: $templateID) {
                            ForEach($preferences.bodyTemplates) { $template in
                                TextField("Name", text: $template.name).tag(template.id)
                            }
                        }
                        .frame(width: 170, height: 110)
                        AddRemoveButtons {
                            let new = BodyTemplate.environment("equation*")
                            preferences.bodyTemplates.append(new); templateID = new.id
                        } remove: {
                            preferences.bodyTemplates.removeAll { $0.id == templateID }
                        }
                    }
                    if let index = preferences.bodyTemplates.firstIndex(where: { $0.id == templateID }) {
                        VStack(alignment: .leading) {
                            TextField("Before the body", text: $preferences.bodyTemplates[index].head, axis: .vertical)
                            TextField("After the body", text: $preferences.bodyTemplates[index].tail, axis: .vertical)
                        }
                        .font(.body.monospaced())
                    } else {
                        Text("Select a template to edit it.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 110)
                    }
                }
                Picker("For new equations", selection: $preferences.documentBodyTemplateID) {
                    Text("None").tag(UUID?.none)
                    ForEach(preferences.bodyTemplates) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("For services", selection: $preferences.serviceBodyTemplateID) {
                    Text("None").tag(UUID?.none)
                    ForEach(preferences.bodyTemplates) { Text($0.name).tag(Optional($0.id)) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            preambleID = preambleID ?? preferences.preambles.first?.id
            templateID = templateID ?? preferences.bodyTemplates.first?.id
        }
    }
}

struct TypesettingSettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var editingID: UUID?
    @State private var check: String?

    var index: Int? {
        let id = editingID ?? preferences.configuration.id
        return preferences.configurations.firstIndex { $0.id == id }
    }

    var body: some View {
        Form {
            Section("Configuration") {
                HStack {
                    Picker("Used for typesetting", selection: Binding(get: { preferences.configuration.id },
                                                                      set: { preferences.configurationID = $0 })) {
                        ForEach(preferences.configurations) { Text($0.name).tag($0.id) }
                    }
                    Menu {
                        Button("Duplicate") {
                            var copy = preferences.configuration
                            copy.id = UUID(); copy.name += " copy"
                            preferences.configurations.append(copy); preferences.configurationID = copy.id
                        }
                        Button("New") {
                            let new = CompositionConfiguration(name: "Configuration \(preferences.configurations.count + 1)")
                            preferences.configurations.append(new); preferences.configurationID = new.id
                        }
                        Button("Delete", role: .destructive) {
                            guard preferences.configurations.count > 1 else { return }
                            preferences.configurations.removeAll { $0.id == preferences.configuration.id }
                            preferences.configurationID = preferences.configurations.first?.id
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                }
            }
            if let index {
                let configuration = $preferences.configurations[index]
                Section("Engine") {
                    TextField("Name", text: configuration.name)
                    Picker("Engine", selection: configuration.engine) {
                        ForEach(Engine.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Find programs through a login shell", isOn: configuration.useLoginShell)
                Toggle("Precompile preambles (faster pdfLaTeX and LaTeX)", isOn: $preferences.precompilePreambles)
                    .help("Each preamble is dumped once into a format file, so later runs start faster")
                        .help("Adds the PATH your shell profile sets up, for TeX installations outside the usual places")
                }
                Section("Programs") {
                    ForEach(Program.allCases) { program in
                        ProgramRow(program: program, configuration: configuration)
                    }
                    HStack {
                        Button("Check Installation") { check = installationReport(preferences.configurations[index]) }
                        Button("Reset Paths") {
                            preferences.configurations[index].paths = [:]
                            check = installationReport(preferences.configurations[index])
                        }
                        .help("Forget the chosen program paths and find the programs again")
                        if let check { Text(check).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                }
                Section {
                    ForEach(ScriptPlace.allCases) { place in
                        ScriptEditor(title: place.title, explanation: place.explanation, script: Binding(
                            get: { configuration.wrappedValue.scripts[place] ?? ProcessingScript() },
                            set: { configuration.wrappedValue.scripts[place] = $0 }))
                    }
                } header: {
                    Text("Scripts")
                } footer: {
                    Text("Scripts get $CURRENTDIRECTORY, $INPUTFILE, $INPUTTEXFILE, $OUTPUTPDFFILE, $OUTPUTPDFFILE2 and $OUTPUTDVIFILE.").font(.caption)
                }
            }
            Section("Margins (points, added around the cropped equation)") {
                HStack {
                    MarginField(title: "Top", value: $preferences.margins.top)
                    MarginField(title: "Left", value: $preferences.margins.left)
                    MarginField(title: "Right", value: $preferences.margins.right)
                    MarginField(title: "Bottom", value: $preferences.margins.bottom)
                }
            }
            Section {
                ForEach(preferences.additionalFiles, id: \.self) { path in
                    HStack {
                        Image(systemName: FileManager.default.fileExists(atPath: path) ? "doc" : "exclamationmark.triangle")
                        Text(path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { preferences.additionalFiles.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("Remove \(path)")
                    }
                }
                Button("Add Files…") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseDirectories = true
                    if panel.runModal() == .OK { preferences.additionalFiles += panel.urls.map(\.path).filter { !preferences.additionalFiles.contains($0) } }
                }
            } header: {
                Text("Additional Files")
            } footer: {
                Text("Style files, images and other inputs made available to every typesetting (linked into the working folder).").font(.caption)
            }
        }
        .formStyle(.grouped)
    }

    func installationReport(_ configuration: CompositionConfiguration) -> String {
        let environment = configuration.environment()
        let needed: [Program] = [configuration.engine.compiler] + (configuration.engine == .latexDvipdf ? [.dvipdf] : []) + [.gs]
        return needed.map { program in
            if let path = configuration.resolvedPath(program, in: environment) { return "✓ \(program.rawValue): \(path)" }
            return "✗ \(program.rawValue) not found" + (program == .gs ? " (only needed for EPS and outlined PDF)" : "")
        }.joined(separator: "\n")
    }
}

struct ProgramRow: View {
    var program: Program
    @Binding var configuration: CompositionConfiguration

    var body: some View {
        let found = configuration.resolvedPath(program, in: configuration.environment())
        LabeledContent {
            HStack {
                TextField("Path", text: Binding(get: { configuration.paths[program] ?? "" },
                                                set: { configuration.paths[program] = $0.isEmpty ? nil : $0 }),
                          prompt: Text(found ?? "not found"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 250)
                TextField("Arguments", text: Binding(get: { configuration.arguments(for: program).joined(separator: " ") },
                                                     set: { configuration.arguments[program] = $0.split(separator: " ").map(String.init) }),
                          prompt: Text("arguments"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 90)
                    .help("Extra arguments for \(program.rawValue)")
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.directoryURL = URL(fileURLWithPath: "/Library/TeX/texbin")
                    if panel.runModal() == .OK, let url = panel.url { configuration.paths[program] = url.path }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: found == nil ? "xmark.circle" : "checkmark.circle").foregroundStyle(found == nil ? .orange : .green)
                Text(program.title)
            }
        }
    }
}

struct MarginField: View {
    var title: String
    @Binding var value: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: $value, format: .number).labelsHidden().frame(width: 70)
        }
    }
}

struct ScriptEditor: View {
    var title: String
    var explanation: String
    @Binding var script: ProcessingScript

    var body: some View {
        DisclosureGroup {
            Picker("Source", selection: $script.source) {
                Text("Script text").tag(ProcessingScript.Source.text)
                Text("Script file").tag(ProcessingScript.Source.file)
            }
            .pickerStyle(.segmented)
            TextField("Shell", text: $script.shell)
            if script.source == .text {
                TextEditor(text: $script.content).font(.body.monospaced()).frame(height: 70)
            } else {
                HStack {
                    TextField("File", text: $script.path)
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        if panel.runModal() == .OK, let url = panel.url { script.path = url.path }
                    }
                }
            }
        } label: {
            Toggle(isOn: $script.enabled) {
                VStack(alignment: .leading) {
                    Text(title)
                    Text(explanation).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ExportSettings: View {
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        Form {
            Section("Drag and Copy") {
                Picker("Format", selection: $preferences.dragFormat) {
                    ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("Scale") {
                    HStack {
                        TextField("Scale", value: $preferences.exportOptions.scalePercent, format: .number).frame(width: 60).labelsHidden()
                        Text("%").foregroundStyle(.secondary)
                    }
                }
                Toggle("Include the background colour", isOn: $preferences.exportOptions.includeBackgroundColor)
            }
            Section("Images") {
                LabeledContent("Resolution") {
                    Picker("Resolution", selection: $preferences.exportOptions.bitmapDPI) {
                        Text("72 dpi (LaTeXiT)").tag(72.0)
                        Text("144 dpi (Retina)").tag(144.0)
                        Text("300 dpi (print)").tag(300.0)
                        Text("600 dpi").tag(600.0)
                    }
                    .labelsHidden().fixedSize()
                }
                LabeledContent("JPEG quality") {
                    Slider(value: $preferences.exportOptions.jpegQuality, in: 10...100, step: 5) { Text("Quality") }
                        .labelsHidden()
                    Text("\(Int(preferences.exportOptions.jpegQuality))%").monospacedDigit().frame(width: 40)
                }
                ColorPicker("JPEG background", selection: $preferences.exportOptions.jpegBackground.color, supportsOpacity: false)
            }
            Section("LaTeX Text") {
                Toggle("Preamble", isOn: $preferences.exportOptions.textPreamble)
                Toggle("Environment ($…$, \\[…\\], align*)", isOn: $preferences.exportOptions.textEnvironment)
                Toggle("Body", isOn: $preferences.exportOptions.textBody)
            }
            Section("PDF") {
                Toggle("Embed the LaTeX as invisible text too", isOn: $preferences.exportOptions.pdfInvisibleGraphicsMetadata)
                    .help("Keeps the LaTeX when another app copies the drawing but drops annotations, as in LaTeXiT")
                Toggle("…and in PDFs with outlined fonts", isOn: $preferences.exportOptions.outlinedFontsInvisibleGraphicsMetadata)
                Picker("Outlined fonts: Ghostscript device", selection: $preferences.exportOptions.outlinedFontsWriteEngine) {
                    Text("pdfwrite").tag("pdfwrite")
                    Text("ps2write").tag("ps2write")
                }
                Picker("Outlined fonts: PDF version", selection: $preferences.exportOptions.outlinedFontsCompatibilityLevel) {
                    ForEach(["1.4", "1.5", "1.6", "1.7"], id: \.self) { Text($0).tag($0) }
                }
            }
            Section {
                TextField("pdftocairo", text: $preferences.exportOptions.pdfToCairoPath, prompt: Text("found automatically if installed"))
                TextField("pdf2svg", text: $preferences.exportOptions.pdfToSVGPath, prompt: Text("found automatically if installed"))
            } header: {
                Text("SVG")
            } footer: {
                Text("Without these, SVG is made with TeX Live’s dvisvgm, which is always available.").font(.caption)
            }
        }
        .formStyle(.grouped)
    }
}

struct LibrarySettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var selection: UUID?

    var body: some View {
        Form {
            Section("History") {
                Toggle("Move repeated equations to the top instead of adding them again", isOn: $preferences.smartHistory)
                Toggle("Keep only equations that are used (copied, dragged, exported or put in the library)", isOn: $preferences.historyOnlyWhenUsed)
                    .help("LaTeXiT’s “smart history”")
                Toggle("Pause the history", isOn: $preferences.historyPaused)
                    .help("While paused, nothing new is added")
                Toggle("Delete unlocked entries older than", isOn: $preferences.historyDeleteOld)
                if preferences.historyDeleteOld {
                    Stepper("\(preferences.historyDays) days", value: $preferences.historyDays, in: 1...3650)
                }
                Toggle("Show library and history equations in Spotlight", isOn: $preferences.indexInSpotlight)
                    .onChange(of: preferences.indexInSpotlight) { _, on in
                        if on { Spotlight.reindex(library: AppModel.shared.library) } else { Spotlight.removeAll() }
                    }
            }
            Section("Library") {
                Picker("Rows", selection: $preferences.libraryRowStyle) {
                    ForEach(LibraryRowStyle.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("File") {
                    Text(AppModel.shared.libraryURL.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            Section {
                Toggle("Drag and copy library and history equations as text in text editors", isOn: $preferences.encapsulationsEnabled)
                List(selection: $selection) {
                    ForEach($preferences.encapsulations) { $encapsulation in
                        HStack {
                            Image(systemName: preferences.encapsulation?.id == encapsulation.id ? "checkmark" : "")
                                .frame(width: 14).foregroundStyle(Color.accentColor)
                            TextField("Template", text: $encapsulation.template).font(.body.monospaced())
                        }
                        .tag(encapsulation.id)
                    }
                }
                .frame(height: 140)
                HStack {
                    AddRemoveButtons {
                        let new = Encapsulation(template: "#")
                        preferences.encapsulations.append(new); selection = new.id
                    } remove: {
                        preferences.encapsulations.removeAll { $0.id == selection }
                    }
                    Spacer()
                    Button("Use Selected") { preferences.encapsulationID = selection }.disabled(selection == nil)
                }
            } header: {
                Text("Text Templates")
            } footer: {
                Text("@ is replaced by the equation’s title, # by its LaTeX.").font(.caption)
            }
        }
        .formStyle(.grouped)
    }
}

struct ServiceSettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var selection: UUID?

    var body: some View {
        Form {
            Section("When Typesetting from Another App") {
                Toggle("Use the selection’s text colour", isOn: $preferences.serviceRespectsColor)
                Toggle("Use the selection’s font size", isOn: $preferences.serviceRespectsPointSize)
                if preferences.serviceRespectsPointSize {
                    LabeledContent("Size factor") {
                        TextField("Factor", value: $preferences.servicePointSizeFactor, format: .number).frame(width: 60).labelsHidden()
                    }
                }
                Toggle("Align equations on the text baseline", isOn: $preferences.serviceRespectsBaseline)
                Toggle("Add the equations to the history", isOn: $preferences.serviceUsesHistory)
                Button("Keyboard Shortcuts for Services…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts")!)
                }
            }
            Section {
                Table($preferences.serviceFilters, selection: $selection) {
                    TableColumn("On") { $filter in Toggle("On", isOn: $filter.enabled).labelsHidden() }.width(28)
                    TableColumn("Find (regular expression)") { $filter in TextField("Find", text: $filter.input).labelsHidden().font(.body.monospaced()) }
                    TableColumn("Replace with") { $filter in TextField("Replace", text: $filter.output).labelsHidden().font(.body.monospaced()) }
                }
                .frame(height: 130)
                AddRemoveButtons {
                    preferences.serviceFilters.append(ServiceFilter(enabled: true, input: "", output: ""))
                } remove: {
                    preferences.serviceFilters.removeAll { $0.id == selection }
                }
            } header: {
                Text("Text Filters")
            } footer: {
                Text("Applied to text sent by services before looking for equations; $1 is the first group.").font(.caption)
            }
        }
        .formStyle(.grouped)
    }
}

struct AdvancedSettings: View {
    @Bindable private var preferences = Preferences.shared
    @Bindable private var app = AppModel.shared
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                ForEach(EditorModel.SyncPlace.allCases, id: \.self) { place in
                    ScriptEditor(title: place.title, explanation: "Runs with $INPUTFILE set to the synchronized file.", script: Binding(
                        get: { preferences.syncScripts[place.rawValue] ?? ProcessingScript() },
                        set: { preferences.syncScripts[place.rawValue] = $0 }))
                }
                Toggle("New windows keep a .tex file", isOn: $preferences.syncNewDocuments)
                if preferences.syncNewDocuments {
                    LabeledContent("In folder") {
                        HStack {
                            Text(preferences.syncFolder).lineLimit(1).truncationMode(.middle)
                            Button("Choose…") {
                                let panel = NSOpenPanel()
                                panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
                                if panel.runModal() == .OK, let url = panel.url { preferences.syncFolder = url.path }
                            }
                        }
                    }
                    HStack(spacing: 16) {
                        Toggle("Preamble", isOn: $preferences.syncPreamble)
                        Toggle("Environment", isOn: $preferences.syncEnvironment)
                        Toggle("Body", isOn: $preferences.syncBody)
                    }
                }
            } header: {
                Text("Synchronized Text Files")
            } footer: {
                Text("Open a .tex file with File ▸ Open and Synchronize, or save one with “Keep the file in sync”: the file is rewritten at each typesetting, and edits made in other apps are typeset here.").font(.caption)
            }
            Section("Palettes") {
                LabeledContent("Installed") { Text("\(app.palettes.count) palettes") }
                HStack {
                    Button("Install Palette…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.latexPalette]
                        panel.treatsFilePackagesAsDirectories = false
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        do { try app.installPalette(url); message = "Installed \(url.deletingPathExtension().lastPathComponent)." }
                        catch { message = error.localizedDescription }
                    }
                    Button("Show Palettes Folder") { NSWorkspace.shared.open(AppModel.userPalettesFolder) }
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                Text("LaTeXiT’s .latexpalette files can be installed here.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
