import Foundation
@main struct Check {
    static func main() {
        for enabled in [false,true] { for paused in [false,true] { for configured in [false,true] {
            var policy=AutoConnectionPolicy()
            precondition(policy.startup(enabled:enabled,paused:paused,configured:configured) == (enabled && !paused && configured))
            precondition(!policy.startup(enabled:true,paused:false,configured:true))
        } } }
        print("Auto-connect opt-in, configured profile, persisted pause and single startup intent passed")
    }
}
