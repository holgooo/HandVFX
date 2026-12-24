import SwiftUI
import UIKit
import Foundation

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r, g, b, a: Double
        switch cleaned.count {
        case 8:
            r = Double((value >> 24) & 0xFF) / 255.0
            g = Double((value >> 16) & 0xFF) / 255.0
            b = Double((value >> 8) & 0xFF) / 255.0
            a = Double(value & 0xFF) / 255.0
        default:
            r = Double((value >> 16) & 0xFF) / 255.0
            g = Double((value >> 8) & 0xFF) / 255.0
            b = Double(value & 0xFF) / 255.0
            a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    var hexString: String {
        let uiColor = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
            if a < 0.999 {
                return String(format: "#%02X%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)), Int(round(a * 255)))
            }
            return String(format: "#%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
        }
        return "#FFFFFF"
    }
}

enum VFXTheme {
    static let ink = Color(hex: "#080B17")
    static let inkRaised = Color(hex: "#10162A")
    static let panel = Color(hex: "#151C32")
    static let lavender = Color(hex: "#8C73FF")
    static let violet = Color(hex: "#B46CFF")
    static let aqua = Color(hex: "#5BE7D2")
    static let amber = Color(hex: "#FFCC7A")
    static let rose = Color(hex: "#FF738E")
    static let textPrimary = Color(hex: "#F7F8FF")
    static let textSecondary = Color(hex: "#AAB4CE")
    static let textMuted = Color(hex: "#7D89A6")
    static let hairline = Color.white.opacity(0.10)
    static let card = Color.white.opacity(0.065)
}

struct VFXBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: "#070A16"), Color(hex: "#11132A"), Color(hex: "#0B1020")], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(VFXTheme.lavender.opacity(0.22)).frame(width: 360, height: 360).blur(radius: 100).offset(x: 150, y: -310)
            Circle().fill(VFXTheme.aqua.opacity(0.13)).frame(width: 320, height: 320).blur(radius: 110).offset(x: -170, y: 330)
        }
        .ignoresSafeArea()
    }
}

struct VFXCapsuleButtonStyle: ButtonStyle {
    var filled: Bool = false
    var tint: Color = VFXTheme.lavender
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(filled ? Color(hex: "#0B0E1E") : VFXTheme.textPrimary)
            .padding(.horizontal, 18)
            .frame(minHeight: 46)
            .background(
                Capsule().fill(filled ? tint : Color.white.opacity(configuration.isPressed ? 0.15 : 0.08))
            )
            .overlay(Capsule().stroke(filled ? Color.clear : VFXTheme.hairline, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
