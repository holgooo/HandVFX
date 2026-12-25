import SwiftUI

/// Developer-only overlay for calibrating the native 虚式·茈 effect. It shows
/// the raw Vision landmarks, the state machine values and the measured
/// state+render time. Never shown unless Settings → Diagnostics is enabled.
struct HollowPurpleDebugOverlay: View {
    @EnvironmentObject private var model: AppModel

    private static let connections: [(Int, Int)] = [
        (0, 1), (1, 2), (2, 3), (3, 4),
        (0, 5), (5, 6), (6, 7), (7, 8),
        (0, 9), (9, 10), (10, 11), (11, 12),
        (0, 13), (13, 14), (14, 15), (15, 16),
        (0, 17), (17, 18), (18, 19), (19, 20),
        (5, 9), (9, 13), (13, 17),
    ]

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                for hand in model.latestTracking.hands where hand.points.count >= 21 {
                    var path = Path()
                    for (a, b) in Self.connections {
                        let p0 = point(hand.points[a], in: size)
                        let p1 = point(hand.points[b], in: size)
                        path.move(to: p0)
                        path.addLine(to: p1)
                    }
                    context.stroke(path, with: .color(.cyan.opacity(0.88)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    for p in hand.points where p.confidence > 0.1 {
                        let c = point(p, in: size)
                        context.fill(Path(ellipseIn: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)), with: .color(.white.opacity(0.95)))
                    }
                    let palm = point(hand.palm, in: size)
                    context.fill(Path(ellipseIn: CGRect(x: palm.x - 6, y: palm.y - 6, width: 12, height: 12)), with: .color(.green.opacity(0.9)))
                }
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 5) {
                Text("DEBUG · 虚式·茈 · \(model.hollowStateMachine.phase.rawValue.uppercased())")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                Text(String(
                    format: "charge %.2f · tip %.3fW · speed %.2fW/s · hands %d",
                    model.hollowStateMachine.lastCharge, model.hollowStateMachine.lastTipDistance,
                    model.hollowStateMachine.lastPalmSpeed, model.latestTracking.hands.count
                ))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                Text(String(
                    format: "state %.2fms · render+state %.2fms · particles %d",
                    model.hollowLastStateMs, model.hollowLastFrameMs, model.hollowStateMachine.particles.count
                ))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                HStack(spacing: 8) {
                    Button("强制释放") { model.forceHollowReleaseForDebug() }
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.purple.opacity(0.8), in: Capsule())
                    Button("关闭叠层") { model.hollowDebugOverlay = false }
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                }
            }
            .foregroundStyle(.white)
            .padding(10)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.top, 110)
            .padding(.leading, 18)
        }
    }

    private func point(_ p: TrackedPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: CGFloat(min(1.3, max(-0.3, p.x))) * size.width,
            y: CGFloat(min(1.3, max(-0.3, p.y))) * size.height
        )
    }
}
