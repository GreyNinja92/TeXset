import SwiftUI
import TeXsurdCore

/// The menu bar's Quick Typeset: type LaTeX anywhere, see it typeset live, then copy or drag it.
struct QuickTypesetView: View {
    @State private var model: EditorModel?
    @Environment(\.openWindow) private var openWindow
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        Group {
            if let model { content(model) } else { Color.clear.frame(width: 380, height: 300) }
        }
        .onAppear {
            if model == nil {
                let editor = EditorModel(seed: .blank)
                editor.mode = .display
                model = editor
            }
        }
    }

    func content(_ model: EditorModel) -> some View {
        @Bindable var model = model
        return VStack(spacing: 10) {
            ZStack {
                CanvasBackground().clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                if let image = model.previewImage, let equation = model.equation {
                    let fit = min(1, 330 / max(image.size.width + 24, 1), 120 / max(image.size.height + 24, 1))
                    Image(nsImage: image)
                        .resizable().interpolation(.high)
                        .frame(width: image.size.width * fit, height: image.size.height * fit)
                        .padding(12)
                        .background(model.backgroundColor.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                        .opacity(model.errors.isEmpty ? 1 : 0.35)
                        .onDrag { Pasteboard.itemProvider(for: [equation], format: preferences.dragFormat, includeText: false) }
                        .help("Drag into another app")
                } else {
                    Text(model.errors.first?.message ?? "Type LaTeX below")
                        .font(.callout).foregroundStyle(model.errors.isEmpty ? Color.secondary : Color.red)
                        .multilineTextAlignment(.center).padding()
                }
                if model.isTypesetting {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
                }
            }
            .frame(height: 150)

            LaTeXTextView(text: $model.body, errorLines: model.errorLines(inPreamble: false), placeholder: "LaTeX",
                          onTextView: { model.bodyTextView = $0 }, onCommandReturn: { copy(model) },
                          onChange: { model.scheduleLiveTypeset(force: true) })
                .frame(height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 8) {
                Picker("Mode", selection: $model.mode) {
                    ForEach(LaTeXMode.editorModes) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                .onChange(of: model.mode) { model.scheduleLiveTypeset(force: true) }
                Spacer()
                Button { openWindow(value: EditorSeed.equation(model.equation ?? model.request.draft)) } label: {
                    Image(systemName: "macwindow")
                }
                .buttonStyle(.glass)
                .help("Open in a window")
                Button { copy(model) } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.glassProminent)
                .disabled(model.equation == nil)
                .help("Copy as \(preferences.dragFormat.title) (⌘↩)")
            }
        }
        .padding(12)
        .frame(width: 380)
    }

    func copy(_ model: EditorModel) {
        guard let equation = model.equation else { return }
        model.copy(preferences.dragFormat)
        AppModel.shared.addToHistory(equation)
    }
}

extension TypesetRequest {
    /// The request as an equation not yet typeset (opened in a window, it is typeset there).
    var draft: Equation {
        Equation(preamble: preamble, source: body, mode: mode, pointSize: pointSize, color: color, backgroundColor: backgroundColor, title: title)
    }
}
