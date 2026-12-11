import SwiftUI

/// Zoomable / pannable canvas with tap-to-select, brush, eraser and lasso.
/// Coordinates are converted from view space to image pixels so every edit lands
/// on the original canvas position.
struct CanvasView: View {
    @Bindable var model: EditorModel
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var lastPaint: CGPoint?
    @State private var rendered: UIImage?
    @State private var originalImage: UIImage?
    @State private var selectionImage: UIImage?
    @State private var overlayImage: UIImage?
    @State private var negative = false

    var body: some View {
        GeometryReader { geo in
            let fit = fitSize(in: geo.size)
            ZStack {
                CheckerboardBackground(square: 12).frame(width: fit.width, height: fit.height)
                if let rendered { Image(uiImage: rendered).resizable().interpolation(.high).frame(width: fit.width, height: fit.height) }
                if model.comparing, let originalImage {
                    Image(uiImage: originalImage).resizable().frame(width: fit.width, height: fit.height)
                        .mask(HStack(spacing: 0) { Rectangle().frame(width: fit.width * model.compareSplit); Spacer(minLength: 0) })
                    Rectangle().fill(ML.Palette.signal).frame(width: 2, height: fit.height)
                        .offset(x: fit.width * (model.compareSplit - 0.5))
                        .gesture(DragGesture().onChanged { v in
                            model.compareSplit = min(1, max(0, model.compareSplit + v.translation.width / fit.width / 8))
                        })
                }
                if let overlayImage { Image(uiImage: overlayImage).resizable().frame(width: fit.width, height: fit.height).allowsHitTesting(false) }
                if let selectionImage {
                    Image(uiImage: selectionImage).resizable().interpolation(.none).frame(width: fit.width, height: fit.height)
                        .allowsHitTesting(false)
                        .opacity(0.9)
                }
                if !model.lassoPath.isEmpty {
                    Path { p in p.addLines(model.lassoPath.map { CGPoint(x: $0.x / CGFloat(model.width) * fit.width, y: $0.y / CGFloat(model.height) * fit.height) }) }
                        .stroke(ML.Palette.signal, style: StrokeStyle(lineWidth: 2 / scale, dash: [6 / scale]))
                        .frame(width: fit.width, height: fit.height)
                }
                ForEach(Array(model.tapPoints.enumerated()), id: \.offset) { _, p in
                    Circle().fill(p.positive ? ML.Palette.success : ML.Palette.danger)
                        .overlay(Circle().stroke(.white, lineWidth: 2 / scale))
                        .frame(width: 14 / scale, height: 14 / scale)
                        .position(x: CGFloat(p.x) / CGFloat(model.width) * fit.width, y: CGFloat(p.y) / CGFloat(model.height) * fit.height)
                        .transition(.scale)
                }
                .frame(width: fit.width, height: fit.height)
            }
            .frame(width: fit.width, height: fit.height)
            .contentShape(Rectangle())
            .gesture(editGesture(fit: fit), including: model.tool == .move ? .subviews : .all)
            .scaleEffect(scale)
            .offset(offset)
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .simultaneousGesture(magnify)
            .simultaneousGesture(model.tool == .move ? pan : nil)
            .overlay(alignment: .topTrailing) {
                if model.tool == .tap {
                    Picker("", selection: $negative) {
                        Image(systemName: "plus").tag(false)
                        Image(systemName: "minus").tag(true)
                    }
                    .pickerStyle(.segmented).frame(width: 110).padding(10)
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if scale != 1 {
                    Button { withAnimation(ML.spring) { scale = 1; baseScale = 1; offset = .zero; baseOffset = .zero } } label: {
                        Text("\(Int(scale * 100))%").font(ML.Typo.mono).padding(8).background(.ultraThinMaterial, in: Capsule())
                    }
                    .padding(10)
                }
            }
            .onTapGesture(count: 2) { withAnimation(ML.spring) { scale = scale > 1 ? 1 : 2.5; baseScale = scale; if scale == 1 { offset = .zero; baseOffset = .zero } } }
        }
        .background(ML.Palette.ink)
        .task(id: renderKey) { await rerender() }
        .task(id: model.selectionRevision) {
            let sel = model.selection
            selectionImage = await Task.detached { sel.isEmpty ? nil : sel.overlay(color: (141, 122, 254), alpha: 140).uiImage() }.value
        }
        .task { originalImage = model.original.uiImage() }
    }

    private var renderKey: String {
        "\(model.viewMode.rawValue)|\(model.isolate)|\(model.selectedID ?? "")|\(model.revision)"
    }

    @MainActor private func rerender() async {
        let img = model.renderComposite()
        let ov = model.reconstructedOverlay()
        let (a, b) = await Task.detached { (img.uiImage(), ov?.uiImage()) }.value
        withAnimation(.easeOut(duration: 0.18)) { rendered = a; overlayImage = b }
    }

    private func fitSize(in size: CGSize) -> CGSize {
        let ar = CGFloat(model.width) / CGFloat(max(1, model.height))
        let w = min(size.width - 16, (size.height - 16) * ar)
        return CGSize(width: max(1, w), height: max(1, w / ar))
    }

    private func toImage(_ p: CGPoint, fit: CGSize) -> CGPoint {
        CGPoint(x: p.x / fit.width * CGFloat(model.width), y: p.y / fit.height * CGFloat(model.height))
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { v in scale = min(12, max(0.5, baseScale * v.magnification)) }
            .onEnded { _ in baseScale = scale }
    }

    private var pan: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in offset = CGSize(width: baseOffset.width + v.translation.width, height: baseOffset.height + v.translation.height) }
            .onEnded { _ in baseOffset = offset }
    }

    private func editGesture(fit: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let p = toImage(v.location, fit: fit)
                switch model.tool {
                case .brush, .eraser:
                    let from = lastPaint ?? p
                    model.paint(from: from, to: p, erase: model.tool == .eraser)
                    lastPaint = p
                case .lasso:
                    model.lassoPath.append(p)
                default: break
                }
            }
            .onEnded { v in
                let p = toImage(v.location, fit: fit)
                switch model.tool {
                case .tap:
                    if hypot(v.translation.width, v.translation.height) < 8 { model.tap(at: p, positive: !negative) }
                case .lasso:
                    model.finishLasso()
                default: break
                }
                lastPaint = nil
            }
    }
}
