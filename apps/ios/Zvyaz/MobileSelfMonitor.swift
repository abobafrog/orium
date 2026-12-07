import SwiftUI
import Darwin

struct MobileSelfResources {
    let rss:UInt64;let footprint:UInt64
    static func sample()->MobileSelfResources? {
        var info=task_vm_info_data_t()
        var count=mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size/MemoryLayout<integer_t>.size)
        let result=withUnsafeMutablePointer(to:&info){pointer in pointer.withMemoryRebound(to:integer_t.self,capacity:Int(count)){task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count)}}
        guard result==KERN_SUCCESS else{return nil}
        return MobileSelfResources(rss:info.resident_size,footprint:info.phys_footprint)
    }
}
struct MobileSelfMonitorPanel:View {
    @State private var expanded=false
    @State private var resources:MobileSelfResources?
    @Environment(\.scenePhase) private var phase
    var body: some View {
        DisclosureGroup("Мобильный ORIUM: собственная память",isExpanded:$expanded) {
            if let value=resources {
                Text("RSS: \(ByteCountFormatter.string(fromByteCount:Int64(clamping:value.rss),countStyle:.binary))")
                Text("Physical Footprint: \(ByteCountFormatter.string(fromByteCount:Int64(clamping:value.footprint),countStyle:.binary))")
                Text("Разные показатели памяти, не складываются. Публичный Mach task_info; обновляются только при активном экране.").foregroundStyle(.secondary)
            }else{Text("Показатели пока недоступны")}
        }.font(.caption)
        .task(id:"\(phase)-\(expanded)"){guard phase == .active,expanded else{return};while !Task.isCancelled {resources=MobileSelfResources.sample();try? await Task.sleep(for:.seconds(5))}}
    }
}
