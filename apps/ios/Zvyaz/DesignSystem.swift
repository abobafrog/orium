import SwiftUI
import UIKit

enum ZTheme: String, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var title: String { switch self { case .system: "Системная"; case .dark: "Тёмная"; case .light: "Светлая" } }
    var scheme: ColorScheme? { switch self { case .system: nil; case .dark: .dark; case .light: .light } }
}

enum ZColor {
    static let success = Color(uiColor:adaptive(0x7CCD9C,0x217340))
    static let accent = Color(uiColor: adaptive(0xC6D1DD, 0x3E536E))
    static let onAccent = Color(uiColor: adaptive(0x151A21, 0xFFFFFF))
    static let canvas = Color(uiColor: adaptive(0x0B0E13, 0xF0F2F6))
    static let surface = Color(uiColor: adaptive(0x151B24, 0xFFFFFF))
    static let line = Color(uiColor: adaptive(0x293342, 0xDCE1E9))
    static let ink = Color(uiColor: adaptive(0xF0F2F5, 0x202B3A))
    static let muted = Color(uiColor: adaptive(0x9DA7B6, 0x5C6879))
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
            Text(title).font(.title3.weight(.semibold))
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
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: symbol).font(.system(size: 36, weight: .light)).foregroundStyle(ZColor.accent).accessibilityHidden(true)
            Text(title).font(.title2.weight(.semibold))
            Text(detail).font(.body).foregroundStyle(ZColor.muted).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 26)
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
struct ZToolRow: View {
    let symbol: String
    let title: String
    let subtitle: String
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: symbol).font(.title2).foregroundStyle(ZColor.accent).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline).foregroundStyle(ZColor.ink)
                Text(subtitle).font(.subheadline).foregroundStyle(ZColor.muted)
            }
            Spacer(minLength: 4)
            Image(systemName: "arrow.up.right").font(.subheadline).foregroundStyle(ZColor.muted).accessibilityHidden(true)
        }.padding(.vertical, 17).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

struct ZMark: View {
    var body: some View {
        GeometryReader { proxy in
            let s = min(proxy.size.width, proxy.size.height)
            ZStack {
                Circle().stroke(Color.primary.opacity(0.85), lineWidth: s * 0.075).frame(width: s * 0.62, height: s * 0.62)
                Ellipse().stroke(Color.primary.opacity(0.65), lineWidth: s * 0.035).frame(width: s * 0.92, height: s * 0.32).rotationEffect(.degrees(-28))
            }.frame(width: s, height: s)
        }.accessibilityHidden(true)
    }
}


struct ZBackdrop:View {
    var body:some View {
        ZColor.canvas.overlay(alignment:.topTrailing){RadialGradient(colors:[ZColor.accent.opacity(0.09),.clear],center:.topTrailing,startRadius:0,endRadius:400)}.ignoresSafeArea()
    }
}
struct ZHero:View {
    let eyebrow:String
    let title:String
    let detail:String
    let symbol:String
    var color:Color = .cyan
    var body:some View {
        HStack(alignment:.top,spacing:18) {
            VStack(alignment:.leading,spacing:9){Text(eyebrow.uppercased()).font(.system(.caption2,design:.monospaced).weight(.medium)).tracking(2.2).foregroundStyle(color);Text(title).font(.system(.title,design:.rounded).weight(.bold)).tracking(-0.7);Text(detail).font(.subheadline).foregroundStyle(ZColor.muted).fixedSize(horizontal:false,vertical:true)}
            Spacer(minLength:0)
            Image(systemName:symbol).font(.system(size:25,weight:.light)).foregroundStyle(color).frame(width:58,height:58).background(color.opacity(0.09),in:RoundedRectangle(cornerRadius:19)).overlay(RoundedRectangle(cornerRadius:19).stroke(color.opacity(0.2))).accessibilityHidden(true)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,10)
    }
}
struct ZPanel:ViewModifier {
    func body(content:Content)->some View {content.padding(18).background(LinearGradient(colors:[ZColor.surface,ZColor.surface.opacity(0.88)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:23)).overlay(RoundedRectangle(cornerRadius:23).stroke(LinearGradient(colors:[ZColor.line.opacity(1.4),ZColor.line.opacity(0.45)],startPoint:.topLeading,endPoint:.bottomTrailing))).shadow(color:.black.opacity(0.045),radius:12,y:6)}
}
