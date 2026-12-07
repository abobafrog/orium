import Foundation

// One visible device-owner prompt at a time. Any recent approval belongs to
// a separate per-profile lease; this queue never grants authority. Waiters are bounded.
@MainActor enum DeviceAuthenticationQueue {
    private struct Waiter {let id:UUID;let continuation:CheckedContinuation<Bool,Never>}
    private static var owner:UUID?
    private static var waiters:[Waiter]=[]
    static func acquire(_ id:UUID) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation {continuation in
                guard !Task.isCancelled else {continuation.resume(returning:false);return}
                if owner==nil {owner=id;continuation.resume(returning:true)}
                else if waiters.count<8 {waiters.append(Waiter(id:id,continuation:continuation))}
                else {continuation.resume(returning:false)}
            }
        } onCancel: {Task{@MainActor in cancel(id)}}
    }
    private static func cancel(_ id:UUID) {
        if let index=waiters.firstIndex(where:{$0.id==id}) {let waiter=waiters.remove(at:index);waiter.continuation.resume(returning:false)}
    }
    static func release(_ id:UUID) {
        guard owner==id else{return};owner=nil
        if !waiters.isEmpty {let next=waiters.removeFirst();owner=next.id;next.continuation.resume(returning:true)}
    }
}
