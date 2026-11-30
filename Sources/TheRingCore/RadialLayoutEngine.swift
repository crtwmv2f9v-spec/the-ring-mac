import CoreGraphics
import Foundation

// MARK: - Radial Ring Geometry & Hit-Testing Engine

public struct RadialMetrics: Sendable {
    public let scale: CGFloat
    public let deadZoneRadius: CGFloat
    public let innerTrackInnerRadius: CGFloat
    public let innerRadius: CGFloat
    public let innerTrackOuterRadius: CGFloat
    public let outerLockRadius: CGFloat
    public let outerCardRadius: CGFloat
    public let outerMaxActiveRadius: CGFloat
    public let cardSize: CGSize

    public init(
        innerItemCount: Int,
        thumbnailsEnabled: Bool,
        sizeScale: CGFloat = 1.0
    ) {
        let s = max(0.75, min(1.35, sizeScale))
        self.scale = s
        self.deadZoneRadius = round(60 * s)
        self.innerTrackInnerRadius = round(69 * s)
        let baseInner: CGFloat = innerItemCount > 8 ? 156 : 138
        self.innerRadius = round(baseInner * s)
        self.innerTrackOuterRadius = round((baseInner + 46) * s)
        self.outerLockRadius = round((baseInner + 52) * s)
        self.cardSize = thumbnailsEnabled
            ? CGSize(width: round(262 * s), height: round(162 * s))
            : CGSize(width: round(246 * s), height: round(78 * s))
        let outerOffset: CGFloat = thumbnailsEnabled ? 186 : 146
        self.outerCardRadius = round((baseInner + outerOffset) * s)
        self.outerMaxActiveRadius = self.outerCardRadius + round(170 * s)
    }

    /// Required margin from screen edges so center + inner ring + outer cards remain fully visible.
    public var screenClampMarginX: CGFloat {
        outerCardRadius + cardSize.width * 0.5 + 18
    }

    public var screenClampMarginY: CGFloat {
        outerCardRadius + cardSize.height * 0.5 + 18
    }
}

public struct RadialNodePlacement: Equatable, Sendable {
    public let index: Int
    public let angle: CGFloat // radians in SwiftUI coordinates (0 = right, -pi/2 = top, clockwise positive)
    public let position: CGPoint

    public init(index: Int, angle: CGFloat, position: CGPoint) {
        self.index = index
        self.angle = angle
        self.position = position
    }
}

public struct RadialSelection: Equatable, Sendable {
    public let hoveredInnerIndex: Int?
    public let hoveredOuterIndex: Int?
    public let isInCenterHub: Bool
    public let pointerAngle: CGFloat
    public let pointerDistance: CGFloat

    public init(
        hoveredInnerIndex: Int?,
        hoveredOuterIndex: Int?,
        isInCenterHub: Bool,
        pointerAngle: CGFloat,
        pointerDistance: CGFloat
    ) {
        self.hoveredInnerIndex = hoveredInnerIndex
        self.hoveredOuterIndex = hoveredOuterIndex
        self.isInCenterHub = isInCenterHub
        self.pointerAngle = pointerAngle
        self.pointerDistance = pointerDistance
    }

    public static let empty = RadialSelection(
        hoveredInnerIndex: nil,
        hoveredOuterIndex: nil,
        isInCenterHub: true,
        pointerAngle: -.pi / 2,
        pointerDistance: 0
    )
}

public enum RadialLayoutEngine {
    /// Clamps desired cursor anchor inside the screen's local coordinate bounds `(0...size.width, 0...size.height)`.
    public static func clampedCenter(
        desired: CGPoint,
        canvasSize: CGSize,
        metrics: RadialMetrics
    ) -> CGPoint {
        let mx = min(metrics.screenClampMarginX, canvasSize.width * 0.45)
        let my = min(metrics.screenClampMarginY, canvasSize.height * 0.45)
        let clampedX = min(max(desired.x, mx), max(mx, canvasSize.width - mx))
        let clampedY = min(max(desired.y, my), max(my, canvasSize.height - my))
        return CGPoint(x: clampedX, y: clampedY)
    }

    /// Computes evenly distributed inner-ring positions starting at 12 o'clock (-pi/2) going clockwise.
    public static func innerPlacements(
        count: Int,
        center: CGPoint,
        radius: CGFloat
    ) -> [RadialNodePlacement] {
        guard count > 0 else { return [] }
        let step = (2.0 * CGFloat.pi) / CGFloat(count)
        let startAngle = -CGFloat.pi / 2.0
        return (0..<count).map { i in
            let angle = normalizeAngle(startAngle + CGFloat(i) * step)
            let pt = CGPoint(
                x: center.x + cos(angle) * radius,
                y: center.y + sin(angle) * radius
            )
            return RadialNodePlacement(index: i, angle: angle, position: pt)
        }
    }

    /// Fans outer sub-window cards around the active inner node's angle without overlapping cards.
    /// Automatically splits into a wider arc or dual concentric tier when there are many sub-windows.
    public static func outerPlacements(
        count: Int,
        aroundAngle baseAngle: CGFloat,
        center: CGPoint,
        metrics: RadialMetrics,
        canvasSize: CGSize
    ) -> [RadialNodePlacement] {
        guard count > 0 else { return [] }

        let radius = metrics.outerCardRadius
        let cardChord = hypot(metrics.cardSize.width * 0.52, metrics.cardSize.height * 0.92) + 12
        let minStep = min(0.56, max(0.24, cardChord / max(radius, 1)))
        let maxArc = CGFloat.pi * 1.45

        var result: [RadialNodePlacement] = []
        result.reserveCapacity(count)

        let firstTierCap = min(count, max(1, Int(floor(maxArc / minStep)) + 1))
        let effectiveStep: CGFloat = firstTierCap > 1
            ? min(minStep, maxArc / CGFloat(firstTierCap - 1))
            : 0

        for i in 0..<count {
            let tier = i < firstTierCap ? 0 : 1
            let tierIndex = tier == 0 ? i : (i - firstTierCap)
            let tierCount = tier == 0 ? firstTierCap : (count - firstTierCap)
            let tierRadius = tier == 0 ? radius : (radius + metrics.cardSize.height + 16)
            let step = tier == 0 ? effectiveStep : min(minStep * 0.85, maxArc / CGFloat(max(tierCount - 1, 1)))

            let offsetIndex = CGFloat(tierIndex) - CGFloat(tierCount - 1) / 2.0
            let angle = normalizeAngle(baseAngle + offsetIndex * step)
            var pt = CGPoint(
                x: center.x + cos(angle) * tierRadius,
                y: center.y + sin(angle) * tierRadius
            )

            // Keep individual card center safely inside screen canvas bounds.
            let halfW = metrics.cardSize.width * 0.5 + 10
            let halfH = metrics.cardSize.height * 0.5 + 10
            pt.x = min(max(pt.x, halfW), max(halfW, canvasSize.width - halfW))
            pt.y = min(max(pt.y, halfH), max(halfH, canvasSize.height - halfH))

            result.append(RadialNodePlacement(index: i, angle: angle, position: pt))
        }

        return result
    }

    /// Resolves inner & outer selection given pointer position, with radial-lock hysteresis:
    /// Once the user moves past `outerLockRadius` into the outer fan, the active inner sector stays locked
    /// so sweeping across wide outer sub-window cards never accidentally switches to a neighboring app.
    public static func resolveSelection(
        pointer: CGPoint,
        center: CGPoint,
        innerCount: Int,
        previousInnerIndex: Int?,
        outerCountForInner: (Int) -> Int,
        metrics: RadialMetrics,
        canvasSize: CGSize
    ) -> RadialSelection {
        let dx = pointer.x - center.x
        let dy = pointer.y - center.y
        let distance = hypot(dx, dy)
        let angle = atan2(dy, dx)

        guard innerCount > 0 else {
            return RadialSelection(
                hoveredInnerIndex: nil,
                hoveredOuterIndex: nil,
                isInCenterHub: distance <= metrics.deadZoneRadius,
                pointerAngle: angle,
                pointerDistance: distance
            )
        }

        if distance <= metrics.deadZoneRadius {
            return RadialSelection(
                hoveredInnerIndex: previousInnerIndex,
                hoveredOuterIndex: nil,
                isInCenterHub: true,
                pointerAngle: angle,
                pointerDistance: distance
            )
        }

        let innerNodes = innerPlacements(count: innerCount, center: center, radius: metrics.innerRadius)
        let angleChosenInner = nearestSectorIndex(forAngle: angle, placements: innerNodes)

        // Direct hit-test on currently visible outer cards first (covers edge-clamped cards too).
        if let prev = previousInnerIndex, prev >= 0, prev < innerCount {
            let prevOuterCount = outerCountForInner(prev)
            if prevOuterCount > 0 {
                let prevOuter = outerPlacements(
                    count: prevOuterCount,
                    aroundAngle: innerNodes[prev].angle,
                    center: center,
                    metrics: metrics,
                    canvasSize: canvasSize
                )
                if let directCard = prevOuter.first(where: { node in
                    let rect = CGRect(
                        x: node.position.x - metrics.cardSize.width * 0.5 - 8,
                        y: node.position.y - metrics.cardSize.height * 0.5 - 8,
                        width: metrics.cardSize.width + 16,
                        height: metrics.cardSize.height + 16
                    )
                    return rect.contains(pointer)
                }) {
                    return RadialSelection(
                        hoveredInnerIndex: prev,
                        hoveredOuterIndex: directCard.index,
                        isInCenterHub: false,
                        pointerAngle: angle,
                        pointerDistance: distance
                    )
                }
            }
        }

        // Radial lock: if pointer is in outer band and previous inner has outer cards,
        // keep previous inner locked when pointer is within generous range of any of its outer cards.
        let chosenInner: Int
        if distance >= metrics.outerLockRadius,
           let prev = previousInnerIndex,
           prev >= 0, prev < innerCount {
            let prevOuterCount = outerCountForInner(prev)
            if prevOuterCount > 0 {
                let prevOuter = outerPlacements(
                    count: prevOuterCount,
                    aroundAngle: innerNodes[prev].angle,
                    center: center,
                    metrics: metrics,
                    canvasSize: canvasSize
                )
                let nearPrevOuter = prevOuter.contains { node in
                    let rect = CGRect(
                        x: node.position.x - metrics.cardSize.width * 0.5 - 24,
                        y: node.position.y - metrics.cardSize.height * 0.5 - 24,
                        width: metrics.cardSize.width + 48,
                        height: metrics.cardSize.height + 48
                    )
                    return rect.contains(pointer)
                }
                chosenInner = nearPrevOuter ? prev : angleChosenInner
            } else {
                chosenInner = angleChosenInner
            }
        } else {
            chosenInner = angleChosenInner
        }

        let outerCount = outerCountForInner(chosenInner)
        var chosenOuter: Int? = nil

        if outerCount > 0 && distance >= metrics.outerLockRadius {
            let outerNodes = outerPlacements(
                count: outerCount,
                aroundAngle: innerNodes[chosenInner].angle,
                center: center,
                metrics: metrics,
                canvasSize: canvasSize
            )

            // 1. Exact card bounding box hit (with comfortable 8pt padding)
            if let directHit = outerNodes.first(where: { node in
                let rect = CGRect(
                    x: node.position.x - metrics.cardSize.width * 0.5 - 8,
                    y: node.position.y - metrics.cardSize.height * 0.5 - 8,
                    width: metrics.cardSize.width + 16,
                    height: metrics.cardSize.height + 16
                )
                return rect.contains(pointer)
            }) {
                chosenOuter = directHit.index
            } else if distance <= metrics.outerMaxActiveRadius {
                // 2. Nearest card center by Euclidean distance when flicking outward
                var bestIdx: Int?
                var bestDist = CGFloat.greatestFiniteMagnitude
                for node in outerNodes {
                    let d = hypot(pointer.x - node.position.x, pointer.y - node.position.y)
                    if d < bestDist {
                        bestDist = d
                        bestIdx = node.index
                    }
                }
                if bestDist <= max(metrics.cardSize.width, metrics.cardSize.height) * 0.85 {
                    chosenOuter = bestIdx
                }
            }
        }

        return RadialSelection(
            hoveredInnerIndex: chosenInner,
            hoveredOuterIndex: chosenOuter,
            isInCenterHub: false,
            pointerAngle: angle,
            pointerDistance: distance
        )
    }

    public static func nearestSectorIndex(
        forAngle angle: CGFloat,
        placements: [RadialNodePlacement]
    ) -> Int {
        guard !placements.isEmpty else { return 0 }
        var bestIdx = 0
        var bestDiff = CGFloat.greatestFiniteMagnitude
        for node in placements {
            let diff = abs(shortestAngularDelta(from: node.angle, to: angle))
            if diff < bestDiff {
                bestDiff = diff
                bestIdx = node.index
            }
        }
        return bestIdx
    }

    /// Normalizes angle to [-pi, pi].
    public static func normalizeAngle(_ angle: CGFloat) -> CGFloat {
        var a = angle.truncatingRemainder(dividingBy: 2.0 * CGFloat.pi)
        if a > CGFloat.pi { a -= 2.0 * CGFloat.pi }
        if a < -CGFloat.pi { a += 2.0 * CGFloat.pi }
        return a
    }

    /// Shortest signed delta from `a` to `b` in [-pi, pi].
    public static func shortestAngularDelta(from a: CGFloat, to b: CGFloat) -> CGFloat {
        normalizeAngle(b - a)
    }
}

// MARK: - Coordinate Conversion & Window Snap Geometry

public enum ScreenGeometry {
    /// Converts a Cocoa screen visibleFrame (bottom-left global origin) to AXUIElement top-left global origin.
    /// `primaryScreenHeight` MUST be `NSScreen.screens[0].frame.height`.
    public static func cocoaRectToAXRect(_ cocoaRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: cocoaRect.origin.x,
            y: primaryScreenHeight - cocoaRect.maxY,
            width: cocoaRect.width,
            height: cocoaRect.height
        )
    }

    /// Converts an AX/CG top-left global point into Cocoa bottom-left global coordinates.
    public static func axPointToCocoaPoint(_ axPoint: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: axPoint.x, y: primaryScreenHeight - axPoint.y)
    }

    /// Converts a Cocoa global point into local SwiftUI top-left coordinates for `screenFrame`.
    public static func cocoaPointToSwiftUILocal(_ cocoaPoint: CGPoint, screenFrame: CGRect) -> CGPoint {
        CGPoint(
            x: cocoaPoint.x - screenFrame.minX,
            y: screenFrame.maxY - cocoaPoint.y
        )
    }

    /// Computes target AX rect for a snap action inside a given Cocoa `visibleFrame`.
    public static func snapTargetAXRect(
        action: WindowSnapAction,
        visibleFrameCocoa: CGRect,
        primaryScreenHeight: CGFloat,
        gap: CGFloat = 6
    ) -> CGRect {
        let usable = visibleFrameCocoa.insetBy(dx: gap, dy: gap)
        let targetCocoa: CGRect
        switch action {
        case .leftHalf:
            targetCocoa = CGRect(
                x: usable.minX,
                y: usable.minY,
                width: floor((usable.width - gap) * 0.5),
                height: usable.height
            )
        case .rightHalf:
            let halfW = floor((usable.width - gap) * 0.5)
            targetCocoa = CGRect(
                x: usable.maxX - halfW,
                y: usable.minY,
                width: halfW,
                height: usable.height
            )
        case .maximize:
            targetCocoa = usable
        case .center:
            let w = floor(usable.width * 0.74)
            let h = floor(usable.height * 0.78)
            targetCocoa = CGRect(
                x: usable.minX + floor((usable.width - w) * 0.5),
                y: usable.minY + floor((usable.height - h) * 0.5),
                width: w,
                height: h
            )
        }
        return cocoaRectToAXRect(targetCocoa, primaryScreenHeight: primaryScreenHeight)
    }
}
