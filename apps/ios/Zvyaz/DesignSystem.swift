import SwiftUI
import UIKit

enum ZTheme: String, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var title: String { switch self { case .system: L("System"); case .dark: L("Dark"); case .light: L("Light") } }
    var scheme: ColorScheme? { switch self { case .system: nil; case .dark: .dark; case .light: .light } }
}

enum ZColor {
    static let amber = Color(uiColor: adaptive(0xFFD17A, 0x965300))
    static let success = Color(uiColor: adaptive(0x53D588, 0x087143))
    static let accent = Color(uiColor: adaptive(0x73B1FF, 0x005BCA))
    static let onAccent = Color(uiColor: adaptive(0x001835, 0xFFFFFF))
    static let canvas = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let line = Color(uiColor: .separator)
    static let ink = Color.primary
    static let muted = Color.secondary
    static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    static func adaptive(_ dark: UInt32, _ light: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) }
    }
}

struct ZPage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content }
                .frame(maxWidth: 760, alignment: .leading).padding(20).frame(maxWidth: .infinity)
        }.background(ZBackdrop()).foregroundStyle(ZColor.ink)
    }
}
struct ZSectionTitle: View {
    let title: String
    var detail: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(ZColor.muted) }
        }.accessibilityElement(children: .combine)
    }
}
struct ZStatus: View {
    @ObservedObject var model: ConnectionModel
    var body: some View {
        Label(model.statusLabel, systemImage: model.connected ? "checkmark.shield" : model.connectionRequested ? "arrow.triangle.2.circlepath" : "circle.dashed")
            .font(.subheadline.weight(.medium)).foregroundStyle(model.connected ? ZColor.success : ZColor.accent)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(ZColor.surface, in: Capsule()).overlay(Capsule().strokeBorder(ZColor.line, lineWidth: 1))
            .accessibilityIdentifier("connection.status")
    }
}
struct ZEmpty: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.subheadline).foregroundStyle(ZColor.muted).fixedSize(horizontal: false, vertical: true)
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 32)
    }
}
struct ZFailure: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.circle").font(.callout)
            .foregroundStyle(ZColor.ink).padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityIdentifier("connection.error")
    }
}
struct ZBackdrop: View {
    var body: some View { ZColor.canvas.ignoresSafeArea() }
}

struct ZPanel: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(16).background(ZColor.surface, in: RoundedRectangle(cornerRadius: 14))
    }
}
