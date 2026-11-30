import AppKit
import SwiftUI
import TheRingCore

// MARK: - Luxury Frosted Glass Dual-Ring Overlay View

struct RingOverlayView: View {
    @ObservedObject var controller: RingOverlayController
    @ObservedObject var thumbnailService: ThumbnailService

    var body: some View {
        let metrics = controller.currentMetrics
        let center = controller.ringCenter
        let innerNodes = RadialLayoutEngine.innerPlacements(
            count: controller.innerItems.count,
            center: center,
            radius: metrics.innerRadius
        )
        let activeInnerIdx = controller.selection.hoveredInnerIndex
        let activeInnerItem = activeInnerIdx.flatMap {
            controller.innerItems.indices.contains($0) ? controller.innerItems[$0] : nil
        }
        let activeInnerAngle: CGFloat? = activeInnerIdx.flatMap {
            innerNodes.indices.contains($0) ? innerNodes[$0].angle : nil
        }
        let activeAccent = Color(hex: activeInnerItem?.accentHex ?? "#5AC8FA")
        let outerNodes: [RadialNodePlacement] = {
            guard let item = activeInnerItem, let baseAngle = activeInnerAngle else { return [] }
            return RadialLayoutEngine.outerPlacements(
                count: item.outerItems.count,
                aroundAngle: baseAngle,
                center: center,
                metrics: metrics,
                canvasSize: controller.canvasSize
            )
        }()

        ZStack(alignment: .topLeading) {
            // Ultra-sheer atmospheric vignette + outside-click dismiss
            RadialGradient(
                colors: [
                    Color.black.opacity(0.06),
                    Color.black.opacity(0.01)
                ],
                center: UnitPoint(
                    x: center.x / max(controller.canvasSize.width, 1),
                    y: center.y / max(controller.canvasSize.height, 1)
                ),
                startRadius: metrics.innerTrackOuterRadius * 0.6,
                endRadius: max(controller.canvasSize.width, controller.canvasSize.height) * 0.72
            )
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                controller.dismiss()
            }

            // Real hardware behind-window deep frosted glass annular ring track
            let ringDiameter = metrics.innerTrackOuterRadius * 2
            ZStack {
                VisualEffectGlass(
                    shape: .donut(
                        innerRadius: metrics.innerTrackInnerRadius,
                        outerRadius: metrics.innerTrackOuterRadius
                    ),
                    material: .fullScreenUI,
                    isEmphasized: false
                )
                .frame(width: ringDiameter, height: ringDiameter)

                FrostedGrainLayer(opacity: 0.036)
                    .frame(width: ringDiameter, height: ringDiameter)
                    .mask(
                        DonutMaskShape(
                            innerRadius: metrics.innerTrackInnerRadius,
                            outerRadius: metrics.innerTrackOuterRadius
                        )
                        .fill(style: FillStyle(eoFill: true))
                    )
            }
            .shadow(color: .black.opacity(0.28), radius: 28, y: 10)
            .shadow(color: activeAccent.opacity(0.18), radius: 22)
            .position(center)
            .allowsHitTesting(false)

            // Precision glass optics: sheen, beveled specular rims, dial ticks, glowing sector wedge, tether ray
            RingBackdropCanvas(
                center: center,
                metrics: metrics,
                innerCount: controller.innerItems.count,
                selectedInnerAngle: activeInnerAngle,
                selectedInnerColor: activeAccent,
                selectedOuterPoint: controller.selection.hoveredOuterIndex.flatMap { idx in
                    outerNodes.indices.contains(idx) ? outerNodes[idx].position : nil
                },
                pointerLocal: controller.pointerLocal,
                isInCenterHub: controller.selection.isInCenterHub
            )
            .allowsHitTesting(false)

            // Outer Ring: Spacious Frosted Glass Sub-Window / Sub-Task Cards
            if let innerItem = activeInnerItem {
                ForEach(Array(zip(outerNodes, innerItem.outerItems)), id: \.1.id) { placement, outer in
                    let isSelected = controller.selection.hoveredOuterIndex == placement.index
                    OuterWindowCard(
                        item: outer,
                        thumbnail: thumbnailService.cachedThumbnail(for: outer.windowNumber),
                        showThumbnail: controller.settingsStore.settings.enableLiveThumbnails && outer.windowNumber != nil,
                        isSelected: isSelected,
                        cardSize: metrics.cardSize,
                        scale: metrics.scale,
                        accentColor: Color(hex: innerItem.accentHex),
                        hoveredActionID: controller.hoveredActionID,
                        onHoverAction: { controller.hoveredActionID = $0 },
                        onSelect: { controller.commitOuterItem(outer) },
                        onClose: { controller.performClose(on: outer) },
                        onMinimize: { controller.performMinimize(on: outer) },
                        onSnap: { action in controller.performSnap(on: outer, action: action) },
                        onPin: { controller.performPinToWorkspace(on: outer) }
                    )
                    .position(placement.position)
                    .zIndex(isSelected ? 35 : 20)
                    .transition(.scale(scale: 0.90).combined(with: .opacity))
                }
            }

            // Inner Ring: Enlarged App Icons / Task Workspace Medallions
            ForEach(Array(zip(innerNodes, controller.innerItems)), id: \.1.id) { placement, item in
                let isSelected = activeInnerIdx == placement.index
                InnerRingNodeView(
                    item: item,
                    index: placement.index,
                    scale: metrics.scale,
                    isSelected: isSelected,
                    onTap: { controller.commitInnerItem(item) },
                    onHide: { controller.performHideApp(on: item) }
                )
                .position(placement.position)
                .zIndex(isSelected ? 30 : 15)
            }

            // Center Hub: Luxury Frosted Glass Orb + Mode Switch
            CenterHubView(
                diameter: metrics.deadZoneRadius * 2,
                mode: controller.displayMode,
                selectedInner: activeInnerItem,
                selectedOuter: controller.selectedOuterItem,
                isSticky: controller.isStickyMode,
                isEmpty: controller.innerItems.isEmpty,
                onToggleMode: { controller.toggleMode() }
            )
            .position(center)
            .zIndex(40)

            // Frosted Glass Floating Footer Pill
            VStack(spacing: 8) {
                if !controller.accessibilityGranted {
                    HStack(spacing: 9) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                        Text("未授「辅助功能」权限：无法全局监听中键/F3或切换子窗口")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white)
                        Button("去授权") {
                            controller.openSettingsFromOverlay()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(
                        ZStack {
                            VisualEffectGlass(shape: .capsule, material: .fullScreenUI, isEmphasized: false)
                            Capsule().fill(Color.black.opacity(0.16))
                        }
                    )
                    .overlay(Capsule().stroke(Color.orange.opacity(0.72), lineWidth: 1))
                    .shadow(color: .black.opacity(0.24), radius: 14, y: 4)
                }

                if let banner = controller.statusBanner {
                    Text(banner)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(activeAccent.opacity(0.84))
                                .shadow(color: activeAccent.opacity(0.42), radius: 12, y: 3)
                        )
                }

                HStack(spacing: 14) {
                    Label(
                        controller.displayMode.title,
                        systemImage: controller.displayMode == .appsAndWindows ? "macwindow.on.rectangle" : "square.stack.3d.up.fill"
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.55), radius: 2.5, y: 1)

                    Rectangle()
                        .fill(Color.white.opacity(0.28))
                        .frame(width: 1, height: 13)

                    Text("按住 F3 / 中键滑选松手即切 · Tab 切模式 · 滚轮切子窗 · W/M/L/R/F/C · Esc 退出")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.90))
                        .shadow(color: .black.opacity(0.55), radius: 2.5, y: 1)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(
                    ZStack {
                        VisualEffectGlass(shape: .capsule, material: .fullScreenUI, isEmphasized: false)
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.18),
                                        Color(red: 0.08, green: 0.10, blue: 0.16).opacity(0.16)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    }
                )
                .overlay(
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.55), Color.white.opacity(0.14), Color.white.opacity(0.30)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                )
                .shadow(color: .black.opacity(0.24), radius: 16, y: 5)
            }
            .position(x: controller.canvasSize.width * 0.5, y: controller.canvasSize.height - 52)
            .zIndex(50)
        }
        .frame(width: controller.canvasSize.width, height: controller.canvasSize.height)
        .scaleEffect(controller.isVisible ? 1.0 : 0.91)
        .opacity(controller.isVisible ? 1.0 : 0.0)
        .animation(.spring(response: 0.21, dampingFraction: 0.80), value: controller.isVisible)
        .animation(.spring(response: 0.17, dampingFraction: 0.84), value: controller.selection.hoveredInnerIndex)
        .animation(.easeOut(duration: 0.10), value: controller.selection.hoveredOuterIndex)
        .onContinuousHover(coordinateSpace: .local) { phase in
            if case .active(let loc) = phase {
                controller.updatePointerLocal(loc)
            }
        }
    }
}

// MARK: - Optical Glass Ring Canvas (Sheen, Bevels, Ticks, Active Sector Spotlight)

private struct RingBackdropCanvas: View {
    let center: CGPoint
    let metrics: RadialMetrics
    let innerCount: Int
    let selectedInnerAngle: CGFloat?
    let selectedInnerColor: Color
    let selectedOuterPoint: CGPoint?
    let pointerLocal: CGPoint
    let isInCenterHub: Bool

    var body: some View {
        Canvas { ctx, _ in
            let innerEdge = metrics.innerTrackInnerRadius
            let outerEdge = metrics.innerTrackOuterRadius
            let trackMid = (outerEdge + innerEdge) * 0.5
            let trackWidth = outerEdge - innerEdge

            // 1. Airy crystalline frost glaze & top-lit optical sheen over the deep behind-window blur
            let ringRect = CGRect(
                x: center.x - trackMid,
                y: center.y - trackMid,
                width: trackMid * 2,
                height: trackMid * 2
            )
            let ringPath = Path(ellipseIn: ringRect)
            ctx.stroke(
                ringPath,
                with: .linearGradient(
                    Gradient(colors: [
                        Color.white.opacity(0.22),
                        Color(red: 0.10, green: 0.13, blue: 0.20).opacity(0.11),
                        Color(red: 0.06, green: 0.08, blue: 0.14).opacity(0.17)
                    ]),
                    startPoint: CGPoint(x: center.x - outerEdge * 0.65, y: center.y - outerEdge),
                    endPoint: CGPoint(x: center.x + outerEdge * 0.65, y: center.y + outerEdge)
                ),
                lineWidth: trackWidth
            )

            // 2. Subtle precision dial hairlines (48 micro ticks around inner perimeter)
            for i in 0..<48 {
                let a = CGFloat(i) * (2.0 * .pi / 48.0)
                let major = (i % 4 == 0)
                let r1 = innerEdge + 3
                let r2 = innerEdge + (major ? 8 : 5.5)
                var tick = Path()
                tick.move(to: CGPoint(x: center.x + cos(a) * r1, y: center.y + sin(a) * r1))
                tick.addLine(to: CGPoint(x: center.x + cos(a) * r2, y: center.y + sin(a) * r2))
                ctx.stroke(tick, with: .color(Color.white.opacity(major ? 0.13 : 0.06)), lineWidth: major ? 1.0 : 0.7)
            }

            // 3. Soft sector dividers between apps/tasks
            if innerCount > 1 {
                let step = (2.0 * CGFloat.pi) / CGFloat(innerCount)
                let offset = -CGFloat.pi / 2.0 - step * 0.5
                for i in 0..<innerCount {
                    let a = offset + CGFloat(i) * step
                    var seg = Path()
                    seg.move(to: CGPoint(x: center.x + cos(a) * (innerEdge + 11), y: center.y + sin(a) * (innerEdge + 11)))
                    seg.addLine(to: CGPoint(x: center.x + cos(a) * (outerEdge - 6), y: center.y + sin(a) * (outerEdge - 6)))
                    ctx.stroke(seg, with: .color(Color.white.opacity(0.08)), lineWidth: 0.9)
                }
            }

            // 4. Luminous frosted highlight wedge for hovered inner sector
            if let angle = selectedInnerAngle, innerCount > 0 {
                let halfSpan = min(CGFloat.pi / CGFloat(max(innerCount, 3)), 0.44)

                var wedge = Path()
                wedge.addArc(
                    center: center,
                    radius: trackMid,
                    startAngle: .radians(Double(angle - halfSpan)),
                    endAngle: .radians(Double(angle + halfSpan)),
                    clockwise: false
                )
                ctx.stroke(
                    wedge,
                    with: .radialGradient(
                        Gradient(colors: [
                            selectedInnerColor.opacity(0.08),
                            selectedInnerColor.opacity(0.28),
                            selectedInnerColor.opacity(0.42)
                        ]),
                        center: center,
                        startRadius: innerEdge,
                        endRadius: outerEdge
                    ),
                    style: StrokeStyle(lineWidth: trackWidth - 2, lineCap: .butt)
                )

                // Soft glowing outer rim beacon arc
                var outerGlowWide = Path()
                outerGlowWide.addArc(
                    center: center,
                    radius: outerEdge - 1,
                    startAngle: .radians(Double(angle - halfSpan)),
                    endAngle: .radians(Double(angle + halfSpan)),
                    clockwise: false
                )
                ctx.stroke(
                    outerGlowWide,
                    with: .color(selectedInnerColor.opacity(0.32)),
                    style: StrokeStyle(lineWidth: 7, lineCap: .round)
                )
                ctx.stroke(
                    outerGlowWide,
                    with: .color(Color.white.opacity(0.92)),
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                )
            }

            // 5. Crisp beveled specular crystal rims on inner & outer donut edges
            let outerRim = Path(ellipseIn: CGRect(
                x: center.x - outerEdge,
                y: center.y - outerEdge,
                width: outerEdge * 2,
                height: outerEdge * 2
            ))
            ctx.stroke(
                outerRim,
                with: .linearGradient(
                    Gradient(colors: [
                        Color.white.opacity(0.64),
                        Color.white.opacity(0.18),
                        Color.white.opacity(0.10),
                        Color.white.opacity(0.36)
                    ]),
                    startPoint: CGPoint(x: center.x - outerEdge, y: center.y - outerEdge),
                    endPoint: CGPoint(x: center.x + outerEdge, y: center.y + outerEdge)
                ),
                lineWidth: 1.5
            )

            let innerRim = Path(ellipseIn: CGRect(
                x: center.x - innerEdge,
                y: center.y - innerEdge,
                width: innerEdge * 2,
                height: innerEdge * 2
            ))
            ctx.stroke(
                innerRim,
                with: .linearGradient(
                    Gradient(colors: [
                        Color.white.opacity(0.24),
                        Color.white.opacity(0.46)
                    ]),
                    startPoint: CGPoint(x: center.x - innerEdge, y: center.y - innerEdge),
                    endPoint: CGPoint(x: center.x + innerEdge, y: center.y + innerEdge)
                ),
                lineWidth: 1.25
            )

            // 6. Delicate outer orbit guide ring
            let outerGuide = Path(ellipseIn: CGRect(
                x: center.x - metrics.outerCardRadius,
                y: center.y - metrics.outerCardRadius,
                width: metrics.outerCardRadius * 2,
                height: metrics.outerCardRadius * 2
            ))
            ctx.stroke(
                outerGuide,
                with: .color(Color.white.opacity(0.075)),
                style: StrokeStyle(lineWidth: 1.0, dash: [5, 8])
            )

            // 7. Optical light tether from center hub -> hovered outer window card
            if let targetPt = selectedOuterPoint {
                var ray = Path()
                ray.move(to: center)
                ray.addLine(to: targetPt)
                ctx.stroke(
                    ray,
                    with: .linearGradient(
                        Gradient(colors: [
                            selectedInnerColor.opacity(0.15),
                            selectedInnerColor.opacity(0.75),
                            Color.white.opacity(0.85)
                        ]),
                        startPoint: center,
                        endPoint: targetPt
                    ),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                )
            } else if !isInCenterHub, let angle = selectedInnerAngle {
                let end = CGPoint(
                    x: center.x + cos(angle) * (metrics.innerRadius - 18),
                    y: center.y + sin(angle) * (metrics.innerRadius - 18)
                )
                var ray = Path()
                ray.move(to: center)
                ray.addLine(to: end)
                ctx.stroke(
                    ray,
                    with: .color(selectedInnerColor.opacity(0.45)),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
                )
            }
        }
    }
}

// MARK: - Center Hub (Spacious Frosted Glass Orb)

private struct CenterHubView: View {
    let diameter: CGFloat
    let mode: RingDisplayMode
    let selectedInner: RingInnerItem?
    let selectedOuter: RingOuterItem?
    let isSticky: Bool
    let isEmpty: Bool
    let onToggleMode: () -> Void

    var body: some View {
        let accent = Color(hex: selectedInner?.accentHex ?? "#5AC8FA")

        Button(action: onToggleMode) {
            ZStack {
                VisualEffectGlass(shape: .circle, material: .fullScreenUI, isEmphasized: false)
                    .frame(width: diameter, height: diameter)

                FrostedGrainLayer(opacity: 0.036)
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.white.opacity(0.24),
                                Color(red: 0.10, green: 0.13, blue: 0.20).opacity(0.14),
                                Color(red: 0.06, green: 0.08, blue: 0.14).opacity(0.22)
                            ],
                            center: .topLeading,
                            startRadius: 4,
                            endRadius: diameter * 0.9
                        )
                    )
                    .frame(width: diameter, height: diameter)
                    .overlay(
                        Circle().strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.68),
                                    accent.opacity(0.50),
                                    Color.white.opacity(0.16),
                                    Color.white.opacity(0.36)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.5
                        )
                    )
                    .shadow(color: .black.opacity(0.28), radius: 20, y: 6)

                VStack(spacing: 4) {
                    if isEmpty {
                        Image(systemName: "circle.dashed")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Text("无可用项")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                    } else if let outer = selectedOuter {
                        if let icon = outer.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 22, height: 22)
                        }
                        Text(outer.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(width: diameter * 0.78)
                        Text(outer.subtitle)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                            .frame(width: diameter * 0.74)
                    } else if let inner = selectedInner {
                        if let icon = inner.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 24, height: 24)
                        } else {
                            Image(systemName: inner.symbolName ?? "square.stack.3d.up.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(accent)
                        }
                        Text(inner.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .frame(width: diameter * 0.78)
                        Text(inner.badgeCount > 0 ? "\(inner.badgeCount) 个子项" : "点击切模式")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(accent)
                    }

                    Text(mode.shortLabel)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.20), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.28), lineWidth: 0.7))
                        .padding(.top, 1)
                }
                .shadow(color: .black.opacity(0.55), radius: 2.5, y: 1)
            }
        }
        .buttonStyle(.plain)
        .help("点击或按 Tab 切换：应用窗口 / 任务工作区\(isSticky ? "（已锁定点选）" : "")")
    }
}

// MARK: - Inner Ring Node (Enlarged App / Task Medallion)

private struct InnerRingNodeView: View {
    let item: RingInnerItem
    let index: Int
    let scale: CGFloat
    let isSelected: Bool
    let onTap: () -> Void
    let onHide: () -> Void

    var body: some View {
        let accent = Color(hex: item.accentHex)
        let baseIconSize: CGFloat = round(48 * scale)
        let activeIconSize: CGFloat = round(58 * scale)
        let iconSize = isSelected ? activeIconSize : baseIconSize
        let boxSize: CGFloat = round(70 * scale)

        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 3) {
                    ZStack {
                        // Subtle glass focus medallion behind hovered icon
                        if isSelected {
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [accent.opacity(0.38), accent.opacity(0.06)],
                                        center: .center,
                                        startRadius: 4,
                                        endRadius: boxSize * 0.56
                                    )
                                )
                                .frame(width: boxSize * 1.06, height: boxSize * 1.06)
                                .overlay(
                                    Circle().stroke(Color.white.opacity(0.28), lineWidth: 1)
                                )
                        }

                        if let nsIcon = item.icon {
                            Image(nsImage: nsIcon)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: iconSize, height: iconSize)
                                .opacity(item.isHidden ? 0.48 : 1.0)
                        } else {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [accent.opacity(0.95), accent.opacity(0.62)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: iconSize, height: iconSize)
                                .overlay(
                                    Circle().stroke(Color.white.opacity(0.36), lineWidth: 1.2)
                                )
                                .overlay(
                                    Image(systemName: item.symbolName ?? "square.stack.3d.up.fill")
                                        .font(.system(size: round((isSelected ? 24 : 20) * scale), weight: .semibold))
                                        .foregroundStyle(.white)
                                )
                        }
                    }
                    .shadow(color: isSelected ? accent.opacity(0.55) : .black.opacity(0.42), radius: isSelected ? 14 : 6, y: 3)

                    if item.isActive {
                        Circle()
                            .fill(Color(red: 0.25, green: 0.90, blue: 0.48))
                            .frame(width: 5.5, height: 5.5)
                            .shadow(color: Color.green.opacity(0.8), radius: 4)
                    }
                }
                .frame(width: boxSize, height: boxSize)
                .scaleEffect(isSelected ? 1.08 : 1.0)

                // Sub-window / sub-task count pill
                if item.badgeCount > 0 {
                    Text("\(item.badgeCount)")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(
                                isSelected
                                    ? accent.opacity(0.96)
                                    : Color(red: 0.08, green: 0.09, blue: 0.13).opacity(0.84)
                            )
                        )
                        .overlay(Capsule().stroke(Color.white.opacity(0.34), lineWidth: 0.8))
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                        .offset(x: 4, y: -3)
                }

                // Refined index numeral (1..9)
                if index < 9 {
                    Text("\(index + 1)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(isSelected ? 0.9 : 0.48))
                        .offset(x: -boxSize + 15, y: boxSize - 15)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if case .runningApp = item.target {
                Button(item.isHidden ? "显示应用" : "隐藏应用", action: onHide)
            }
        }
    }
}

// MARK: - Outer Sub-Window / Sub-Task Frosted Glass Card

private struct OuterWindowCard: View {
    let item: RingOuterItem
    let thumbnail: NSImage?
    let showThumbnail: Bool
    let isSelected: Bool
    let cardSize: CGSize
    let scale: CGFloat
    let accentColor: Color
    let hoveredActionID: String?
    let onHoverAction: (String?) -> Void
    let onSelect: () -> Void
    let onClose: () -> Void
    let onMinimize: () -> Void
    let onSnap: (WindowSnapAction) -> Void
    let onPin: () -> Void

    private let cornerRadius: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if showThumbnail, let thumb = thumbnail {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: cardSize.width - 24, height: round(92 * scale))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                    )
            }

            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(isSelected ? 0.14 : 0.08))
                        .frame(width: 34, height: 34)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(Color.white.opacity(0.16), lineWidth: 0.7)
                        )

                    if let icon = item.icon {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 26, height: 26)
                            .opacity(item.isMinimized ? 0.52 : 1.0)
                    } else {
                        Image(systemName: item.symbolName ?? "macwindow")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(accentColor)
                    }
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.58), radius: 2.5, y: 1)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(item.isLiveMatched ? (item.isMinimized ? Color.orange : Color(red: 0.25, green: 0.90, blue: 0.48)) : Color.gray)
                            .frame(width: 6, height: 6)
                            .shadow(color: item.isLiveMatched && !item.isMinimized ? Color.green.opacity(0.6) : .clear, radius: 3)
                        Text(item.subtitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)
            }

            // Tactile window-management micro toolbar on selected live window card
            if isSelected && item.isLiveMatched {
                HStack(spacing: 5) {
                    MicroActionButton(id: "\(item.id)-L", symbol: "rectangle.lefthalf.filled", helpText: "左半屏 (L)", hoveredID: hoveredActionID, onHoverChanged: onHoverAction) { onSnap(.leftHalf) }
                    MicroActionButton(id: "\(item.id)-R", symbol: "rectangle.righthalf.filled", helpText: "右半屏 (R)", hoveredID: hoveredActionID, onHoverChanged: onHoverAction) { onSnap(.rightHalf) }
                    MicroActionButton(id: "\(item.id)-F", symbol: "arrow.up.left.and.arrow.down.right", helpText: "铺满 (F)", hoveredID: hoveredActionID, onHoverChanged: onHoverAction) { onSnap(.maximize) }
                    MicroActionButton(id: "\(item.id)-C", symbol: "viewfinder", helpText: "居中 (C)", hoveredID: hoveredActionID, onHoverChanged: onHoverAction) { onSnap(.center) }
                    Spacer(minLength: 4)
                    MicroActionButton(id: "\(item.id)-P", symbol: "pin.fill", tint: accentColor, helpText: "钉入任务工作区", hoveredID: hoveredActionID, onHoverChanged: onHoverAction) { onPin() }
                    MicroActionButton(id: "\(item.id)-M", symbol: "minus", helpText: "最小化/还原 (M)", hoveredID: hoveredActionID, onHoverChanged: onHoverAction) { onMinimize() }
                    MicroActionButton(id: "\(item.id)-W", symbol: "xmark", tint: Color(red: 1.0, green: 0.42, blue: 0.42), helpText: "关闭窗口 (W)", hoveredID: hoveredActionID, onHoverChanged: onHoverAction) { onClose() }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: cardSize.width, alignment: .leading)
        .frame(minHeight: cardSize.height)
        .background(
            ZStack {
                VisualEffectGlass(
                    shape: .roundedRect(cornerRadius: cornerRadius),
                    material: .fullScreenUI,
                    isEmphasized: false
                )

                FrostedGrainLayer(opacity: 0.035)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

                // Airy frosted crystal glaze + luminous selected highlight
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isSelected
                                ? [
                                    accentColor.opacity(0.32),
                                    Color.white.opacity(0.14),
                                    Color(red: 0.08, green: 0.11, blue: 0.19).opacity(0.24)
                                ]
                                : [
                                    Color.white.opacity(0.20),
                                    Color(red: 0.09, green: 0.12, blue: 0.19).opacity(0.13),
                                    Color(red: 0.05, green: 0.07, blue: 0.13).opacity(0.21)
                                ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        )
        .modifier(
            SpecularGlassBorder(
                cornerRadius: cornerRadius,
                accentColor: isSelected ? accentColor : nil,
                lineWidth: isSelected ? 1.7 : 1.15
            )
        )
        .shadow(
            color: isSelected ? accentColor.opacity(0.34) : .black.opacity(0.24),
            radius: isSelected ? 20 : 12,
            y: isSelected ? 7 : 4
        )
        .scaleEffect(isSelected ? 1.045 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onTapGesture {
            onSelect()
        }
    }
}

private struct MicroActionButton: View {
    let id: String
    let symbol: String
    var tint: Color = .white.opacity(0.88)
    let helpText: String
    let hoveredID: String?
    let onHoverChanged: (String?) -> Void
    let action: () -> Void

    var body: some View {
        let hovered = (hoveredID == id)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovered ? .white : tint)
                .frame(width: 25, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovered ? Color.white.opacity(0.28) : Color.white.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.white.opacity(hovered ? 0.36 : 0.12), lineWidth: 0.7)
                )
        }
        .buttonStyle(.plain)
        .onHover { entering in
            onHoverChanged(entering ? id : (hoveredID == id ? nil : hoveredID))
        }
        .help(helpText)
    }
}

// MARK: - Color Hex Helper

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        switch cleaned.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        default:
            r = 0.35; g = 0.65; b = 1.0
        }
        self.init(red: r, green: g, blue: b)
    }
}
