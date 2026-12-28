#if !os(macOS)
import RawlyEngine
import SwiftUI

/// iPhone: photo on top, one slider at a time, tools within thumb reach.
struct CompactEditorView: View {
    @Bindable var model: EditorModel
    let close: () -> Void
    @State private var selected: [EditorTool: Adjustment] = [.light: .exposure, .color: .temperature, .detail: .texture, .effects: .vignette]
    @State private var dial = CropDial.straighten
    @State private var cropPart: CropPart = {
        #if DEBUG
        // `-tool crop -align YES` for screenshots.
        if UserDefaults.standard.bool(forKey: "align") { return .align }
        #endif
        return .crop
    }()
    @State private var aspect = CropAspect.free
    @State private var exports = false
    #if DEBUG
    @State private var page = SampleMode.page
    #else
    @State private var page = ToolPage.sliders
    #endif
    @State private var asksToDiscard = false
    private let padding = EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)
    private var cropPadding: EdgeInsets { model.tool == .crop ? EdgeInsets(top: 20, leading: 24, bottom: 20, trailing: 24) : padding }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            PhotoCanvas(model: model, padding: cropPadding)
                .overlay { if model.phase == .ready, model.tool == .crop { CropOverlay(model: model, aspect: aspect, padding: cropPadding) } }
                .overlay { if model.phase == .failed { OpenFailedView() } }
                .overlay(alignment: .topTrailing) {
                    if model.showsHistogram { HistogramView(bins: model.histogram).frame(width: 130, height: 64).padding(12).allowsHitTesting(false) }
                }
                .clipped()
            controls.disabled(model.phase != .ready)
            toolBar
        }
        .background(Color.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { await model.open() }
        .editorPresentation(model: model, exports: $exports)
        .sheet(isPresented: $model.showsHistory) {
            HistoryPanel(model: model)
                .presentationDetents([.medium, .large])
                // The photo stays visible and usable above the list.
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .interactiveDismissDisabled()
    }

    private var topBar: some View {
        GlassEffectContainer {
            HStack(spacing: 10) {
                Button("Close", systemImage: "xmark") { if model.isAsset && model.hasUnsavedChanges { asksToDiscard = true } else { close() } }
                    .confirmationDialog("Discard the changes to this photo?", isPresented: $asksToDiscard, titleVisibility: .visible) {
                        Button("Discard Changes", role: .destructive) { model.discardChanges(); close() }
                    }
                Spacer()
                AutoButton(model: model)
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.history.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }.disabled(!model.history.canRedo)
                Spacer()
                EditorMenu(model: model, iconHeight: 23)
                Button("Export", systemImage: "square.and.arrow.up") { exports = true }.disabled(model.phase != .ready)
                if model.isAsset { SaveButton(model: model, close: close) }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .labelStyle(.iconOnly)
            .controlSize(.large)
        }
        .disabled(model.isSaving)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    @ViewBuilder private var controls: some View {
        VStack(spacing: 6) {
            let pages = ToolPage.pages(of: model.tool)
            if !pages.isEmpty {
                Picker("Tools", selection: $page) { ForEach(pages) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 4)
            }
            if model.tool == .presets {
                PresetPanel(model: model, isCompact: true)
            } else if model.tool == .retouch {
                RetouchPanel(model: model, isCompact: true).padding(.bottom, 8)
            } else if model.tool == .layers {
                LayerPanel(model: model, isCompact: true).padding(.bottom, 8)
            } else if model.tool == .masks {
                MaskPanel(model: model, isCompact: true).padding(.bottom, 8)
            } else if page == .curves, model.tool == .light {
                CurveEditor(model: model).frame(height: 220).padding(.horizontal, 24).padding(.bottom, 14)
            } else if page == .mixer, model.tool == .color {
                MixerPanel(model: model).padding(.horizontal, 24).padding(.bottom, 14)
            } else if page == .grading, model.tool == .color {
                GradingPanel(model: model, isCompact: true).padding(.horizontal, 24).padding(.bottom, 14)
            } else if let group = model.tool.group {
                if group == .detail { CleaningControl(model: model).padding(.horizontal, 24) }
                let current = selected[model.tool] ?? group.adjustments[0]
                valueTitle(Text(current.title), current.label(model.recipe[current]))
                dialRow(group.adjustments, selection: current, leading: group == .color ? AnyView(eyedropper) : nil) { item in
                    AdjustmentDial(symbol: item.symbol, title: Text(item.title), value: model.recipe[item], range: item.range, isSelected: item == current)
                } select: { selected[model.tool] = $0 }
                RulerSlider(value: model.value(current), range: current.range, title: Text(current.title), valueLabel: current.label(model.recipe[current]), step: current.step) { model.endChange() }
                    .id(current)
            } else if cropPart == .align {
                VStack(spacing: 12) { CropPartPicker(part: $cropPart); AlignPanel(model: model) }.padding(.horizontal, 24).padding(.bottom, 4)
            } else {
                CropPartPicker(part: $cropPart).padding(.horizontal, 24)
                let value = model.value(dial)
                valueTitle(Text(dial.title), dial.label(value.wrappedValue))
                HStack(spacing: 14) {
                    ForEach(CropDial.allCases) { item in
                        Button { dial = item } label: {
                            AdjustmentDial(symbol: item.symbol, title: Text(item.title), value: model.recipe.geometry[keyPath: item.path], range: item.range, isSelected: item == dial)
                        }
                        .buttonStyle(.plain)
                    }
                }
                RulerSlider(value: value, range: dial.range, title: Text(dial.title), valueLabel: dial.label(value.wrappedValue), step: 1) { model.endChange() }
                    .id(dial)
                CropButtons(model: model, aspect: $aspect).padding(.bottom, 4)
            }
        }
        .padding(.top, 8)
    }

    private var eyedropper: some View {
        Button { model.isPickingWhite.toggle() } label: {
            Image(systemName: "eyedropper").font(.system(size: 18)).frame(width: 48, height: 48)
                .foregroundStyle(model.isPickingWhite ? Color.black : .primary)
                .background(Circle().fill(model.isPickingWhite ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("White Balance")
    }

    private func valueTitle(_ title: Text, _ value: String) -> some View {
        HStack(spacing: 6) {
            title.foregroundStyle(.secondary)
            Text(verbatim: value).monospacedDigit()
        }
        .font(.footnote.weight(.semibold))
        .accessibilityHidden(true)
    }

    private func dialRow(_ items: [Adjustment], selection: Adjustment, leading: AnyView?, @ViewBuilder label: @escaping (Adjustment) -> some View, select: @escaping (Adjustment) -> Void) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    leading
                    ForEach(items) { item in
                        Button { select(item); withAnimation(.snappy) { reader.scrollTo(item, anchor: .center) } } label: { label(item) }
                            .buttonStyle(.plain)
                            .id(item)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
        .id(model.tool)
    }

    private var toolBar: some View {
        HStack(spacing: 2) {
            ForEach(EditorTool.allCases) { tool in
                Button { withAnimation(.snappy) { model.tool = tool; page = .sliders } } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tool.symbol).font(.system(size: 19)).frame(height: 24)
                        Text(tool.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.65)
                    }
                    .foregroundStyle(model.tool == tool ? Color.accentColor : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityShowsLargeContentViewer { Label { Text(tool.title) } icon: { Image(systemName: tool.symbol) } }
                .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .glassEffect()
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }
}

/// Round button with a ring that shows the current value.
struct AdjustmentDial: View {
    let symbol: String
    let title: Text
    let value: Double
    let range: ClosedRange<Double>
    let isSelected: Bool

    var body: some View {
        let part = value / (value < 0 ? -range.lowerBound : range.upperBound)
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2)
            Circle().trim(from: 0, to: abs(part)).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90)).scaleEffect(x: part < 0 ? -1 : 1)
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(isSelected ? .primary : .secondary)
        }
        .frame(width: 48, height: 48)
        .background(Circle().fill(isSelected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
        .contentShape(Circle())
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
#endif
