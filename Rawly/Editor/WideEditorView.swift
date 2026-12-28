import RawlyEngine
import SwiftUI

/// Mac and iPad: photo in the center, all adjustments in a sidebar on the right.
struct WideEditorView: View {
    @Bindable var model: EditorModel
    let close: () -> Void
    @State private var aspect = CropAspect.free
    @State private var exports = false
    @AppStorage("showsCurves") private var showsCurves = false
    @AppStorage("showsMixer") private var showsMixer = false
    @AppStorage("showsGrading") private var showsGrading = false
    private let padding = EdgeInsets(top: 24, leading: 24, bottom: 24, trailing: 24)

    var body: some View {
        PhotoCanvas(model: model, padding: padding)
            .overlay { if model.phase == .ready, model.tool == .crop { CropOverlay(model: model, aspect: aspect, padding: padding) } }
            .overlay { if model.phase == .failed { OpenFailedView() } }
            .ignoresSafeArea(edges: .bottom)
            .task { await model.open() }
            .inspector(isPresented: .constant(true)) {
                // Opaque and neutral: glass would tint the controls with the colors behind them.
                sidebar.background(Color(.sRGB, white: 0.15).ignoresSafeArea()).inspectorColumnWidth(min: 270, ideal: 300, max: 360)
            }
            .navigationTitle(Text(verbatim: ""))
            .toolbar { toolbar }
            .editorPresentation(model: model, exports: $exports)
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeadingCompat) {
            Button("Back to Library", systemImage: "chevron.left") { close() }.disabled(model.isSaving)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.history.canUndo)
            Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }.disabled(!model.history.canRedo)
            AutoButton(model: model)
            Toggle("Before and After", systemImage: "square.split.2x1", isOn: $model.showsSplit).disabled(model.phase != .ready || model.tool == .crop)
            Button("History and Versions", systemImage: "clock.arrow.circlepath") { model.showsHistory.toggle() }
                .disabled(model.phase != .ready)
                .popover(isPresented: $model.showsHistory) { HistoryPanel(model: model) }
            EditorMenu(model: model)
            Button("Export", systemImage: "square.and.arrow.up") { exports = true }.disabled(model.phase != .ready)
        }
        if model.isAsset {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                SaveButton(model: model) { close() }
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            if model.showsHistogram { HistogramView(bins: model.histogram).frame(height: 90).padding([.horizontal, .top]) }
            Picker("Tools", selection: $model.tool) {
                ForEach(EditorTool.allCases) { Image(systemName: $0.symbol).accessibilityLabel(Text($0.title)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.tool == .presets {
                        header(Text(model.tool.title), canReset: false) {}
                        PresetPanel(model: model, isCompact: false)
                    } else if model.tool == .retouch {
                        header(Text(model.tool.title), canReset: false) {}
                        RetouchPanel(model: model, isCompact: false)
                    } else if model.tool == .layers {
                        header(Text(model.tool.title), canReset: false) {}
                        LayerPanel(model: model, isCompact: false)
                    } else if model.tool == .masks {
                        header(Text(model.tool.title), canReset: false) {}
                        MaskPanel(model: model, isCompact: false)
                    } else if let group = model.tool.group {
                        header(Text(model.tool.title), auto: group == .light || group == .color ? group : nil, canReset: group.adjustments.contains { model.recipe[$0] != 0 }) { model.apply { $0.reset(group) } }
                        if group == .color { WhiteBalanceButton(model: model) }
                        ForEach(group.adjustments) { adjustment in
                            SliderRow(value: model.value(adjustment), range: adjustment.range, title: Text(adjustment.title),
                                      valueLabel: adjustment.label(model.recipe[adjustment]), step: adjustment.step) { model.endChange() }
                        }
                        if group == .detail { CleaningControl(model: model); LensCorrectionToggle(model: model) }
                        if group == .light {
                            section("Curves", $showsCurves, isUsed: !model.recipe.curves.isIdentity) { CurveEditor(model: model).frame(height: 270) }
                        }
                        if group == .color {
                            section("Color Mixer", $showsMixer, isUsed: !model.recipe.mixer.isIdentity) { MixerPanel(model: model) }
                            section("Color Grading", $showsGrading, isUsed: !model.recipe.grading.isIdentity) { GradingPanel(model: model) }
                        }
                    } else {
                        header(Text(model.tool.title), canReset: false) {}
                        CropButtons(model: model, aspect: $aspect)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        ForEach(CropDial.allCases) { dial in
                            let value = model.value(dial)
                            SliderRow(value: value, range: dial.range, title: Text(dial.title), valueLabel: dial.label(value.wrappedValue), step: 1) { model.endChange() }
                        }
                        header(Text("Align"), canReset: false) {}
                        AlignPanel(model: model)
                    }
                }
                .padding([.horizontal, .bottom])
            }
            .disabled(model.phase != .ready)
        }
    }

    private func section(_ title: LocalizedStringResource, _ isOpen: Binding<Bool>, isUsed: Bool, @ViewBuilder content: @escaping () -> some View) -> some View {
        DisclosureGroup(isExpanded: isOpen) { content().padding(.top, 10) } label: {
            HStack(spacing: 6) {
                Text(title).font(.headline).foregroundStyle(Color.primary)
                if isUsed { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
            }
        }
        .padding(.top, 4)
    }

    private func header(_ title: Text, auto: Adjustment.Group? = nil, canReset: Bool, reset: @escaping () -> Void) -> some View {
        HStack {
            title.font(.headline)
            Spacer()
            if let auto { Button("Auto") { Task { await model.auto([auto]) } }.buttonStyle(.borderless).font(.callout) }
            if canReset { Button("Reset", action: reset).buttonStyle(.borderless).font(.callout) }
        }
        .frame(minHeight: 24)
    }
}
