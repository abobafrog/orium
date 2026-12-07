import SwiftUI

enum HostPlatform:String,Codable {
    case macos,linux,windows,unknown
    var title:String {switch self {case .macos:"macOS";case .linux:"Linux";case .windows:"Windows";case .unknown:"Система не определена"}}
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
            ZEmpty(symbol:"puzzlepiece.extension",title:"Для этой системы пока недоступно",detail:"Для этой системы компонент ещё не реализован. Терминал и разрешённые локальные проекты работают независимо от него.")
        }.navigationTitle(title)
    }
}
