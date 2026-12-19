@preconcurrency import ActivityKit
import Combine
import UIKit

/// One opt-in activity, event-driven updates, one coalescing bounded worker.
/// No network/background task/APNs, and no authority to open SSH or authenticate.
@MainActor final class ConnectionActivityController: ObservableObject {
    static let shared = ConnectionActivityController()
    @Published private(set) var deviceID: UUID?
    @Published private(set) var error: String?
    private var activity: Activity<ConnectionActivityAttributes>?
    private var observation: AnyCancellable?
    private var worker: Task<Void,Never>?
    private var pending: (ConnectionActivityAttributes.ContentState,Bool)?
    init() {
        // A previous process may have been killed. Never revive its "online" flag.
        for old in Activity<ConnectionActivityAttributes>.activities {
            Task { await old.end(nil,dismissalPolicy:.immediate) }
        }
    }
    func start(_ model: ConnectionModel) {
        guard activity == nil, model.connected, UIApplication.shared.applicationState == .active else {return}
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            error=L("Live Activities are disabled for ORIUM in iOS Settings.");return
        }
        let state=Self.content(name:model.displayName,status:model.status,resuming:false,confirmed:model.connectionObservationDate ?? Date(),sample:model.systemSamples.last)
        do {
            activity=try Activity.request(attributes:ConnectionActivityAttributes(deviceID:model.deviceID),content:ActivityContent(state:state,staleDate:min(state.confirmedAt.addingTimeInterval(30),state.metricAt?.addingTimeInterval(30) ?? .distantFuture)),pushType:nil)
            deviceID=model.deviceID;error=nil
            observation=Publishers.CombineLatest4(model.$status,model.$connectionObservationDate,model.$displayName,model.$systemSamples)
                .sink { [weak self,weak model] status,date,name,samples in
                    guard let self,let model else {return}
                    let state=Self.content(name:name,status:status,resuming:model.connectionRequested,confirmed:date ?? Date(),sample:samples.last)
                    self.enqueue(state,end:status == "disconnected" && !model.connectionRequested)
                }
        } catch {self.error=L("Couldn’t show the Live Activity. Check your iOS permissions.")}
    }
    static func content(name:String,status:String,resuming:Bool,confirmed:Date,sample:SystemMetrics?=nil)->ConnectionActivityAttributes.ContentState {
        var value=ConnectionActivityAttributes.ContentState(name:String(name.prefix(80)),phase:status == "disconnected" && resuming ? "paused":status,confirmedAt:confirmed)
        if let sample,let cpu=sample.cpu?.total.busy,cpu.isFinite,(0...100).contains(cpu),(0..<30).contains(Date().timeIntervalSince(sample.date)) {value.cpuPercent=cpu;value.metricAt=sample.date}
        return value
    }
    func stop() {
        guard let activity else {return}
        observation=nil
        enqueue(.init(name:activity.content.state.name,phase:"disconnected",confirmedAt:Date()),end:true)
    }
    private func enqueue(_ state:ConnectionActivityAttributes.ContentState,end:Bool) {
        pending=(state,end)
        guard worker == nil else {return}
        worker=Task { [weak self] in
            guard let self else {return}
            while let next=self.pending,let current=self.activity {
                self.pending=nil
                let expiry=min(next.0.confirmedAt.addingTimeInterval(30),next.0.metricAt?.addingTimeInterval(30) ?? .distantFuture)
                let content=ActivityContent(state:next.0,staleDate:next.0.live ? expiry:Date())
                if next.1 {
                    self.observation=nil
                    await current.end(content,dismissalPolicy:.immediate)
                    self.activity=nil;self.deviceID=nil;self.pending=nil
                } else {await current.update(content)}
            }
            self.worker=nil
        }
    }
}
