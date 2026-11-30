import AppKit
import CoreImage
import SwiftUI

// MARK: - Native Hardware-Accelerated Behind-Window Frosted Glass Views

/// Defines pixel-perfect alpha masks for `NSVisualEffectView.maskImage` so real
/// behind-window Gaussian blur never bleeds outside circles, capsules, rounded cards, or donut rings.
enum GlassMaskShape: Equatable {
    case circle
    case capsule
    case roundedRect(cornerRadius: CGFloat)
    case donut(innerRadius: CGFloat, outerRadius: CGFloat)
}

struct VisualEffectGlass: NSViewRepresentable {
    let shape: GlassMaskShape
    /// `.fullScreenUI` provides macOS's strongest behind-window Gaussian frosted blur
    /// while remaining substantially clearer and more translucent than `.hudWindow`.
    var material: NSVisualEffectView.Material = .fullScreenUI
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var isEmphasized: Bool = false

    func makeNSView(context: Context) -> MaskedVisualEffectView {
        let view = MaskedVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = isEmphasized
        view.appearance = NSAppearance(named: .darkAqua)
        view.maskShape = shape
        return view
    }

    func updateNSView(_ nsView: MaskedVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
        nsView.isEmphasized = isEmphasized
        nsView.appearance = NSAppearance(named: .darkAqua)
        if nsView.maskShape != shape {
            nsView.maskShape = shape
            nsView.rebuildMaskIfNeeded(force: true)
        }
    }
}

final class MaskedVisualEffectView: NSVisualEffectView {
    var maskShape: GlassMaskShape = .circle
    private var lastMaskSize: CGSize = .zero

    override func layout() {
        super.layout()
        rebuildMaskIfNeeded(force: false)
    }

    func rebuildMaskIfNeeded(force: Bool) {
        let size = bounds.size
        guard size.width > 1 && size.height > 1 else { return }
        if !force && abs(size.width - lastMaskSize.width) < 0.5 && abs(size.height - lastMaskSize.height) < 0.5 {
            return
        }
        lastMaskSize = size
        maskImage = Self.makeMaskImage(size: size, shape: maskShape)
    }

    private static func makeMaskImage(size: CGSize, shape: GlassMaskShape) -> NSImage {
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.clear.setFill()
            rect.fill()

            NSColor.black.setFill()
            switch shape {
            case .circle:
                NSBezierPath(ovalIn: rect).fill()

            case .capsule:
                let r = min(rect.width, rect.height) * 0.5
                NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()

            case .roundedRect(let radius):
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()

            case .donut(let innerRadius, let outerRadius):
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let path = NSBezierPath()
                path.windingRule = .evenOdd
                let outerRect = CGRect(
                    x: center.x - outerRadius,
                    y: center.y - outerRadius,
                    width: outerRadius * 2,
                    height: outerRadius * 2
                )
                let innerRect = CGRect(
                    x: center.x - innerRadius,
                    y: center.y - innerRadius,
                    width: innerRadius * 2,
                    height: innerRadius * 2
                )
                path.appendOval(in: outerRect)
                path.appendOval(in: innerRect)
                path.fill()
            }
            return true
        }
        img.capInsets = NSEdgeInsets()
        img.resizingMode = .stretch
        return img
    }
}

/// Subtle procedural frosted-glass micro-grain tile cached once in memory,
/// lending tactile matte crystal texture without darkening translucency.
enum FrostedNoiseTexture {
    static let tileImage: NSImage? = {
        let dim = 96
        var bytes = [UInt8](repeating: 0, count: dim * dim * 4)
        var state: UInt64 = 0x9E3779B97F4A7C15
        for i in 0..<(dim * dim) {
            // Fast deterministic xorshift64* monochrome grain
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            let v = UInt8((state &* 0x2545F4914F6CDD1D) >> 56)
            let o = i * 4
            bytes[o] = v
            bytes[o + 1] = v
            bytes[o + 2] = v
            bytes[o + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(
                width: dim,
                height: dim,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: dim * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: dim, height: dim))
    }()
}

struct FrostedGrainLayer: View {
    var opacity: Double = 0.032

    var body: some View {
        if let tile = FrostedNoiseTexture.tileImage {
            Image(nsImage: tile)
                .resizable(resizingMode: .tile)
                .blendMode(.overlay)
                .opacity(opacity)
                .allowsHitTesting(false)
        }
    }
}

struct DonutMaskShape: Shape {
    let innerRadius: CGFloat
    let outerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.addEllipse(in: CGRect(
            x: center.x - outerRadius,
            y: center.y - outerRadius,
            width: outerRadius * 2,
            height: outerRadius * 2
        ))
        p.addEllipse(in: CGRect(
            x: center.x - innerRadius,
            y: center.y - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        ))
        return p
    }
}

/// Reusable optical glass ring/surface highlight stroke (crisp top-left specular bevel falloff).
struct SpecularGlassBorder: ViewModifier {
    let cornerRadius: CGFloat
    let accentColor: Color?
    let lineWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: accentColor.map { [
                                Color.white.opacity(0.74),
                                $0.opacity(0.95),
                                $0.opacity(0.42),
                                Color.white.opacity(0.40)
                            ] } ?? [
                                Color.white.opacity(0.56),
                                Color.white.opacity(0.18),
                                Color.white.opacity(0.09),
                                Color.white.opacity(0.32)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: lineWidth
                    )
            )
    }
}
