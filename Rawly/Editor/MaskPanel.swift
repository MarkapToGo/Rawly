import RawlyEngine
import SwiftUI

/// Masks, their parts and their sliders. One panel for all devices.
struct MaskPanel: View {
    @Bindable var model: EditorModel
    let isCompact: Bool
    enum Page { case adjust, area }
    @State private var page = Page.adjust
    @State private var current = Adjustment.exposure
    @State private var renamed: Mask?
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 8 : 14) {
            if isCompact { maskRow } else { maskList }
            if let mask = model.selectedMask {
                Picker("Mask", selection: $page) { Text("Adjust").tag(Page.adjust); Text("Area").tag(Page.area) }
                    .pickerStyle(.segmented).labelsHidden()
                    .padding(.horizontal, isCompact ? 24 : 0)
                if page == .area { area(mask).padding(.horizontal, isCompact ? 24 : 0) } else { adjust(mask) }
            } else {
                Text(model.recipe.masks.isEmpty ? "A mask changes only a part of the photo. Add one to begin." : "Choose a mask or add a new one.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(isCompact ? .center : .leading)
                    .frame(maxWidth: .infinity, minHeight: isCompact ? 90 : 40, alignment: isCompact ? .center : .leading).padding(.horizontal, isCompact ? 24 : 0)
            }
        }
        .onAppear { if model.selectedMask == nil { model.selectMask(model.recipe.masks.last?.id) } }
        // A new shape is placed first and adjusted afterwards.
        .onChange(of: model.masking.part) { if let kind = model.selectedPart?.kind, kind == .brush || kind == .luminance || kind == .color, model.selectedMask?.values.isEmpty == true { page = .area } }
        .alert("Rename Mask", isPresented: Binding { renamed != nil } set: { if !$0 { renamed = nil } }) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let renamed { model.applyMask(renamed.id) { $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines) } } }
        }
    }

    // MARK: Masks

    /// Sidebar: one line per mask with a switch.
    private var maskList: some View {
        VStack(spacing: 4) {
            ForEach(model.recipe.masks) { mask in
                let isSelected = mask.id == model.selectedMask?.id
                HStack(spacing: 8) {
                    Button { model.selectMask(mask.id) } label: {
                        HStack(spacing: 8) { Image(systemName: mask.symbol).frame(width: 22); mask.title.lineLimit(1); Spacer(minLength: 0) }
                            .opacity(mask.isEnabled ? 1 : 0.5).frame(minHeight: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    Button(mask.isEnabled ? "Turn Off" : "Turn On", systemImage: mask.isEnabled ? "eye" : "eye.slash") { model.applyMask(mask.id) { $0.isEnabled.toggle() } }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .background(isSelected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
                .contextMenu { maskMenu(mask) }
            }
            Menu("Add Mask", systemImage: "plus") { MaskKindMenu { model.addMask($0) } }
                .menuIndicator(.hidden).buttonStyle(.bordered).disabled(model.masking.isSearching)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        }
    }

    private var maskRow: some View {
        ScrollViewReader { reader in
            maskChips.onChange(of: model.selectedMask?.id, initial: true) { _, id in withAnimation(.snappy) { reader.scrollTo(id, anchor: .center) } }
        }
    }

    private var maskChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Menu { MaskKindMenu { model.addMask($0) } } label: {
                    Image(systemName: "plus").font(.body.weight(.semibold)).frame(width: 36, height: 36).background(.quaternary, in: .circle)
                }
                .menuIndicator(.hidden).buttonStyle(.plain)
                .accessibilityLabel("Add Mask")
                .disabled(model.masking.isSearching)
                ForEach(model.recipe.masks) { mask in
                    chip(mask.title, symbol: mask.symbol, isSelected: mask.id == model.selectedMask?.id, isDimmed: !mask.isEnabled) { model.selectMask(mask.id) }
                        .contextMenu { maskMenu(mask) }
                }
            }
            .padding(.horizontal, isCompact ? 20 : 0)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ title: Text, symbol: String, isSelected: Bool, isDimmed: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { title } icon: { Image(systemName: symbol) }
                .font(.footnote.weight(.medium)).lineLimit(1)
                .padding(.horizontal, 12).frame(minHeight: 36)
                .foregroundStyle(isSelected ? Color.black : .primary)
                .background(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: .capsule)
                .opacity(isDimmed ? 0.5 : 1)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private func maskMenu(_ mask: Mask) -> some View {
        Button(mask.isEnabled ? "Turn Off" : "Turn On", systemImage: mask.isEnabled ? "eye.slash" : "eye") { model.applyMask(mask.id) { $0.isEnabled.toggle() } }
        Button("Invert", systemImage: "circle.righthalf.filled.inverse") { model.applyMask(mask.id) { $0.isInverted.toggle() } }
        Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateMask(mask) }
        Button("Rename…", systemImage: "pencil") { name = mask.name; renamed = mask }
        Button("Reset Adjustments", systemImage: "arrow.counterclockwise") { model.applyMask(mask.id) { $0.resetAdjustments() } }.disabled(mask.values.isEmpty)
        Divider()
        Button("Delete Mask", systemImage: "trash", role: .destructive) { model.removeMask(mask.id) }
    }

    private var overlayButton: some View {
        Toggle("Show Area", systemImage: "circle.lefthalf.filled.righthalf.striped.horizontal", isOn: $model.masking.showsOverlay).toggleStyle(.button)
    }

    private func more(_ mask: Mask) -> some View {
        Menu("More", systemImage: "ellipsis.circle") { maskMenu(mask) }.menuIndicator(.hidden)
    }

    // MARK: Adjust

    @ViewBuilder private func adjust(_ mask: Mask) -> some View {
        if isCompact {
            HStack {
                overlayButton
                Spacer()
                HStack(spacing: 6) { Text(current.title).foregroundStyle(.secondary); Text(verbatim: current.label(mask[current])).monospacedDigit() }
                    .font(.footnote.weight(.semibold)).accessibilityHidden(true)
                Spacer()
                more(mask)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).padding(.horizontal, 24)
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(Mask.adjustments) { item in
                        Button { current = item } label: { AdjustmentIcon(item: item, value: mask[item], isSelected: item == current) }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            RulerSlider(value: model.maskValue(current), range: current.range, title: Text(current.title), valueLabel: current.label(mask[current]), step: current.step) { model.endChange() }
                .id(current)
        } else {
            HStack { overlayButton; Spacer(); more(mask) }.buttonStyle(.borderless)
            ForEach(Mask.adjustments) { item in
                SliderRow(value: model.maskValue(item), range: item.range, title: Text(item.title), valueLabel: item.label(mask[item]), step: item.step) { model.endChange() }
            }
        }
    }

    // MARK: Area

    @ViewBuilder private func area(_ mask: Mask) -> some View {
        // One line on the iPhone, so the photo keeps its place.
        if isCompact {
            HStack(spacing: 14) { parts(mask); if let part = model.selectedPart { partButtons(mask, part) } }
        } else {
            parts(mask)
            if let part = model.selectedPart { HStack { partButtons(mask, part) } }
        }
        if let part = model.selectedPart { controls(part) }
    }

    private func parts(_ mask: Mask) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(mask.parts) { part in
                    chip(Text(part.kind.title), symbol: part.id == mask.parts[0].id ? part.kind.symbol : part.mode.symbol, isSelected: part.id == model.selectedPart?.id) { model.masking.part = part.id }
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { model.removePart(part.id) }
                        }
                        .accessibilityHint(part.id == mask.parts[0].id ? Text(verbatim: "") : Text(part.mode.title))
                }
                Menu("Combine", systemImage: "plus") {
                    ForEach(MaskPart.Mode.allCases, id: \.self) { mode in
                        Menu(String(localized: mode.title), systemImage: mode.symbol) { MaskKindMenu { model.addMask($0, to: mask.id, mode: mode) } }
                    }
                }
                .menuIndicator(.hidden).font(.footnote).disabled(model.masking.isSearching)
            }
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private func partButtons(_ mask: Mask, _ part: MaskPart) -> some View {
        Group {
            overlayButton
            Toggle("Invert", systemImage: "circle.righthalf.filled.inverse", isOn: Binding { part.isInverted } set: { value in model.applyPart { $0.isInverted = value } }).toggleStyle(.button)
            if part.id != mask.parts[0].id {
                Picker("Combine", selection: Binding { part.mode } set: { value in model.applyPart { $0.mode = value } }) {
                    ForEach(MaskPart.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
            if !isCompact { Spacer() }
            Button("Delete", systemImage: "trash") { model.removePart(part.id) }
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    @ViewBuilder private func controls(_ part: MaskPart) -> some View {
        switch part.shape {
        case .brush:
            Picker("Brush", selection: $model.masking.isErasing) { Text("Paint").tag(false); Text("Erase").tag(true) }.pickerStyle(.segmented).labelsHidden()
            brushRow("Size", $model.masking.brushSize, reset: 30)
            brushRow("Softness", $model.masking.brushSoftness, reset: 60)
            brushRow("Strength", $model.masking.brushStrength, reset: 100)
        case .linear:
            Text("Drag the points in the photo.").font(.footnote).foregroundStyle(.secondary)
        case .radial, .area:
            feather(part)
        case .luminance(let low, let high):
            row("From", low * 100, reset: 0) { value in model.changePart { $0.shape = .luminance(low: min(value / 100, high), high: high) } }
            row("To", high * 100, reset: 100) { value in model.changePart { $0.shape = .luminance(low: low, high: max(value / 100, low)) } }
            feather(part)
        case .color(let l, let a, let b, let tolerance):
            row("Tolerance", tolerance, reset: 30) { value in model.changePart { $0.shape = .color(l: l, a: a, b: b, tolerance: value) } }
            feather(part)
        }
    }

    private func feather(_ part: MaskPart) -> some View {
        row("Feather", part.feather, reset: 0) { value in model.changePart { $0.feather = value } }
    }

    private func row(_ title: LocalizedStringKey, _ value: Double, reset: Double, set: @escaping (Double) -> Void) -> some View {
        SliderRow(value: Binding { value } set: { model.masking.showsOverlay = true; set($0) }, range: 0...100, title: Text(title), valueLabel: value.rounded().formatted(), step: 5, resetValue: reset) { model.endChange() }
    }

    /// Settings of the tool, not of the photo: no undo step.
    private func brushRow(_ title: LocalizedStringKey, _ value: Binding<Double>, reset: Double) -> some View {
        SliderRow(value: Binding { value.wrappedValue } set: { value.wrappedValue = $0; model.masking.showsBrushSize = true }, range: 1...100, title: Text(title), valueLabel: value.wrappedValue.rounded().formatted(), step: 5, resetValue: reset) {
            model.masking.showsBrushSize = false
        }
    }
}

private struct AdjustmentIcon: View {
    let item: Adjustment
    let value: Double
    let isSelected: Bool
    var body: some View {
        #if os(macOS)
        Image(systemName: item.symbol)
        #else
        AdjustmentDial(symbol: item.symbol, title: Text(item.title), value: value, range: item.range, isSelected: isSelected)
        #endif
    }
}

struct MaskKindMenu: View {
    let choose: (MaskKind) -> Void
    var body: some View {
        ForEach([MaskKind.found, MaskKind.drawn, MaskKind.ranges], id: \.self) { group in
            Section { ForEach(group) { kind in Button { choose(kind) } label: { Label { Text(kind.title) } icon: { Image(systemName: kind.symbol) } } } }
        }
    }
}

extension MaskPart.Mode {
    var title: LocalizedStringResource { switch self { case .add: "Add"; case .subtract: "Subtract"; case .intersect: "Intersect" } }
    var symbol: String { switch self { case .add: "plus"; case .subtract: "minus"; case .intersect: "circle.lefthalf.filled" } }
}
