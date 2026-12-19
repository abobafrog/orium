import SwiftUI

enum HostPlatform:String,Codable {
    case macos,linux,windows,unknown
    var title:String {switch self {case .macos:"macOS";case .linux:"Linux";case .windows:"Windows";case .unknown:L("Unknown System")}}
    var symbol:String {switch self {case .macos:"laptopcomputer";case .linux:"server.rack";case .windows:"pc";case .unknown:"desktopcomputer"}}
}
struct UnavailableHostTool:View {
    @ObservedObject var model:ConnectionModel
    let title:String
    var body:some View {
        ZPage {
            Label(title,systemImage:model.hostPlatform.symbol).font(.title2.weight(.semibold))
            Text(model.displayName).font(.headline)
            Text(model.hostSystemName).font(.subheadline).foregroundStyle(ZColor.muted)
            ZEmpty(symbol:"puzzlepiece.extension",title:L("Unavailable on This System"),detail:L("This component isn’t available on this system yet. Terminal and approved local projects work independently."))
        }.navigationTitle(title)
    }
}
