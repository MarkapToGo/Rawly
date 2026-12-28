import CoreImage
import MetalKit
import RawlyEngine
import SwiftUI

enum CanvasLayout {
    /// The photo rectangle in view points, origin at the top left.
    static func rect(content: CGSize, in view: CGSize, padding: EdgeInsets, zoom: CGFloat = 1, offset: CGSize = .zero) -> CGRect {
        let area = CGRect(x: padding.leading, y: padding.top, width: max(view.width - padding.leading - padding.trailing, 1), height: max(view.height - padding.top - padding.bottom, 1))
        guard content.width > 0, content.height > 0 else { return area }
        let scale = min(area.width / content.width, area.height / content.height) * zoom
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: area.midX - size.width / 2 + offset.width, y: area.midY - size.height / 2 + offset.height, width: size.width, height: size.height)
    }

    /// Keeps the photo from leaving the screen.
    static func limit(_ offset: CGSize, content: CGSize, in view: CGSize, padding: EdgeInsets, zoom: CGFloat) -> CGSize {
        let fit = rect(content: content, in: view, padding: padding, zoom: zoom)
        let x = max((fit.width - view.width + padding.leading + padding.trailing) / 2, 0)
        let y = max((fit.height - view.height + padding.top + padding.bottom) / 2, 0)
        return CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }
}

/// Zoom, pan, hold for the original, and the white balance eyedropper.
struct PhotoCanvas: View {
    let model: EditorModel
    var padding = EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)

    @State private var zoomStart: CGFloat?
    @State private var offsetStart: CGSize?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let rect = CanvasLayout.rect(content: model.displaySize, in: size, padding: padding, zoom: model.zoom, offset: model.offset)
            ZStack {
                MetalView(image: model.displayImage, before: model.beforeImage, split: SplitHandle.position(model.splitPosition, photo: rect, width: size.width), rect: rect, isInteracting: model.isInteracting,
                          onMagnification: { model.needsPixels($0) },
                          onScroll: { delta in pan(by: delta, in: size) },
                          onMagnify: { factor in zoom(to: model.zoom * factor, in: size) })
                #if !os(macOS)
                if model.isPainting {
                    BrushSurface(onPaint: { model.paint(at: $0, in: rect, pressure: $1) }, onEnd: { model.endStroke() }, onCancel: { model.cancelStroke() },
                                 onPan: { pan(by: $0, in: size) }, onMagnify: { zoom(to: model.zoom * $0, in: size) })
                }
                if model.isRetouching {
                    BrushSurface(onPaint: { model.paintSpot(at: $0, in: rect, pressure: $1) }, onEnd: { model.endSpot() }, onCancel: { model.cancelSpot() },
                                 onPan: { pan(by: $0, in: size) }, onMagnify: { zoom(to: model.zoom * $0, in: size) })
                }
                #endif
                if let placeholder = model.placeholder {
                    Image(decorative: placeholder, scale: 1).resizable().scaledToFit().padding(padding)
                }
                if model.phase == .loading { LoadingBadge(progress: model.downloadProgress) }
            }
            .contentShape(Rectangle())
            .gesture(tap(in: size))
            .gesture(drag(in: size))
            .simultaneousGesture(magnify(in: size))
            .onLongPressGesture(minimumDuration: 0.2, maximumDistance: 8) {
                if !model.isPickingWhite, !model.isPickingRange, model.masking.pick == nil, !model.isPainting, !model.isRetouching, model.tool != .crop { model.showsOriginal = true }
            } onPressingChanged: { if !$0 { model.showsOriginal = false } }
            .overlay(alignment: .top) {
                if model.showsOriginal {
                    Text("Original").font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 6).glassEffect().padding(padding)
                }
            }
        }
        .background(Color.canvas)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Photo")
        .accessibilityAddTraits(.isImage)
        .accessibilityAction(named: "Show Original") { model.showsOriginal.toggle() }
        .overlay { if model.isSplit { SplitHandle(model: model, padding: padding) } }
        .overlay { if model.tool == .masks, model.phase == .ready, !model.showsOriginal { MaskOverlay(model: model, padding: padding) } }
        .overlay { if model.tool == .layers, model.phase == .ready, !model.showsOriginal { LayerOverlay(model: model, padding: padding) } }
        .overlay { if model.tool == .retouch, model.phase == .ready, !model.showsOriginal { RetouchOverlay(model: model, padding: padding) } }
    }

    private func zoom(to value: CGFloat, in size: CGSize) {
        guard model.tool != .crop else { return }
        let old = model.zoom
        model.zoom = min(max(value, 1), 16)
        let factor = model.zoom / old
        model.offset = CanvasLayout.limit(CGSize(width: model.offset.width * factor, height: model.offset.height * factor), content: model.displaySize, in: size, padding: padding, zoom: model.zoom)
    }

    private func pan(by delta: CGSize, in size: CGSize) {
        guard model.zoom > 1 else { return }
        model.offset = CanvasLayout.limit(CGSize(width: model.offset.width + delta.width, height: model.offset.height + delta.height), content: model.displaySize, in: size, padding: padding, zoom: model.zoom)
    }

    private func magnify(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if zoomStart == nil { zoomStart = model.zoom }
                zoom(to: (zoomStart ?? 1) * value.magnification, in: size)
            }
            .onEnded { _ in zoomStart = nil }
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: model.isPainting || model.isRetouching ? 0 : 6)
            .onChanged { value in
                if model.isRetouching {
                    model.paintSpot(at: value.location, in: CanvasLayout.rect(content: model.displaySize, in: size, padding: padding, zoom: model.zoom, offset: model.offset))
                    return
                }
                if model.isPainting {
                    model.paint(at: value.location, in: CanvasLayout.rect(content: model.displaySize, in: size, padding: padding, zoom: model.zoom, offset: model.offset))
                    return
                }
                guard model.zoom > 1 else { return }
                if offsetStart == nil { offsetStart = model.offset }
                let start = offsetStart ?? .zero
                model.offset = CanvasLayout.limit(CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height),
                                                  content: model.displaySize, in: size, padding: padding, zoom: model.zoom)
            }
            .onEnded { _ in offsetStart = nil; model.endStroke(); model.endSpot() }
    }

    private func tap(in size: CGSize) -> some Gesture {
        SpatialTapGesture(count: 2).onEnded { _ in
            withAnimation(.snappy) {
                if model.zoom > 1 { model.zoom = 1; model.offset = .zero } else { zoom(to: 3, in: size) }
            }
        }
        .exclusively(before: SpatialTapGesture().onEnded { value in
            if model.tool == .layers {
                model.selectLayer(at: value.location, in: CanvasLayout.rect(content: model.displaySize, in: size, padding: padding, zoom: model.zoom, offset: model.offset))
                return
            }
            guard model.isPickingWhite || model.isPickingRange || model.masking.pick != nil else { return }
            let rect = CanvasLayout.rect(content: model.displaySize, in: size, padding: padding, zoom: model.zoom, offset: model.offset)
            guard rect.contains(value.location) else { return }
            let point = CGPoint(x: (value.location.x - rect.minX) / rect.width, y: 1 - (value.location.y - rect.minY) / rect.height)
            if model.masking.pick != nil { model.pickForMask(at: point) } else if model.isPickingWhite { model.pickWhite(at: point) } else { model.pickRange(at: point) }
        })
    }
}

private struct LoadingBadge: View {
    let progress: Double?
    var body: some View {
        HStack(spacing: 10) {
            if let progress {
                ProgressView(value: progress).progressViewStyle(.circular)
                Text("Loading from iCloud…")
            } else {
                ProgressView()
            }
        }
        .font(.footnote)
        .padding(14)
        .glassEffect()
    }
}

extension Color {
    /// Neutral dark gray, so the surroundings do not influence how colors look.
    static let canvas = Color(.sRGB, white: 0.11)
}

// MARK: - Metal

#if os(macOS)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

private struct MetalView: PlatformViewRepresentable {
    let image: CIImage?
    let before: CIImage?
    let split: CGFloat
    let rect: CGRect
    let isInteracting: Bool
    let onMagnification: (CGFloat) -> Void
    let onScroll: (CGSize) -> Void
    let onMagnify: (CGFloat) -> Void

    func makeCoordinator() -> CanvasRenderer { CanvasRenderer() }

    private func make(_ context: Context) -> CanvasMTKView {
        let view = CanvasMTKView(frame: .zero, device: RenderEngine.shared.device)
        view.delegate = context.coordinator
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.framebufferOnly = false
        view.colorPixelFormat = .rgba16Float
        if let layer = view.layer as? CAMetalLayer {
            layer.colorspace = Pipeline.workingSpace
            layer.wantsExtendedDynamicRangeContent = true
        }
        return view
    }

    private func update(_ view: CanvasMTKView, _ context: Context) {
        context.coordinator.image = image
        context.coordinator.before = before
        context.coordinator.split = split
        context.coordinator.rect = rect
        context.coordinator.isInteracting = isInteracting
        context.coordinator.onMagnification = onMagnification
        view.onScroll = onScroll
        view.onMagnify = onMagnify
        #if os(macOS)
        view.needsDisplay = true
        #else
        view.setNeedsDisplay()
        #endif
    }

    #if os(macOS)
    func makeNSView(context: Context) -> CanvasMTKView { make(context) }
    func updateNSView(_ view: CanvasMTKView, context: Context) { update(view, context) }
    #else
    func makeUIView(context: Context) -> CanvasMTKView { make(context) }
    func updateUIView(_ view: CanvasMTKView, context: Context) { update(view, context) }
    #endif
}

final class CanvasMTKView: MTKView {
    var onScroll: ((CGSize) -> Void)?
    var onMagnify: ((CGFloat) -> Void)?
    #if os(macOS)
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
            onMagnify?(exp(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)))
        } else {
            onScroll?(CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
        }
    }
    #endif
}

final class CanvasRenderer: NSObject, MTKViewDelegate {
    var image: CIImage?
    /// Covers the photo left of `split`, in view points.
    var before: CIImage?
    var split: CGFloat = 0
    var rect = CGRect.zero
    var isInteracting = false
    var onMagnification: ((CGFloat) -> Void)?
    private let queue = RenderEngine.shared.device?.makeCommandQueue()
    private let background = CIImage(color: CIColor(red: 0.11, green: 0.11, blue: 0.11, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let pixels = view.drawableSize
        guard view.bounds.width > 0, pixels.width > 0, let drawable = view.currentDrawable, let buffer = queue?.makeCommandBuffer() else { return }
        let bounds = CGRect(origin: .zero, size: pixels)
        var frame = background.cropped(to: bounds)
        if let image, image.extent.width > 0, rect.width > 0 {
            let density = pixels.width / view.bounds.width
            let scale = rect.width * density / image.extent.width
            // View coordinates start at the top, Core Image at the bottom.
            let origin = CGPoint(x: rect.minX * density, y: pixels.height - rect.maxY * density)
            // A hot phone gets the faster filter while a slider moves.
            let isHot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
            func placed(_ image: CIImage) -> CIImage {
                image.transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: scale < 0.6 && !(isInteracting && isHot))
                    .transformed(by: .init(translationX: origin.x, y: origin.y)).cropped(to: bounds)
            }
            frame = placed(image).composited(over: frame)
            if let before {
                let left = CGRect(x: 0, y: 0, width: (split * density).rounded(), height: pixels.height)
                frame = placed(before).cropped(to: left).composited(over: frame)
            }
            if !isInteracting { DispatchQueue.main.async { [onMagnification] in onMagnification?(scale) } }
        }
        let texture = drawable.texture
        let destination = CIRenderDestination(width: Int(pixels.width), height: Int(pixels.height), pixelFormat: view.colorPixelFormat, commandBuffer: buffer) { texture }
        destination.colorSpace = Pipeline.workingSpace
        _ = try? RenderEngine.shared.context.startTask(toRender: frame, from: bounds, to: destination, at: .zero)
        buffer.present(drawable)
        buffer.commit()
    }
}
