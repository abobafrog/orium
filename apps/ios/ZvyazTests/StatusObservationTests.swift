import XCTest
import SwiftUI
import WebKit
import SwiftTerm
import ActivityKit
@testable import Zvyaz

final class StatusObservationTests: XCTestCase {
    func testByteUnitsFollowAppLanguage() {
        for style in [ByteCountFormatStyle.Style.binary, .memory, .file] {
            let bytes: Int64 = 1 << 30
            XCTAssertTrue(AppLanguage.byteString(fromByteCount: bytes, countStyle: style, language: "en").hasSuffix("GB"))
            XCTAssertTrue(AppLanguage.byteString(fromByteCount: bytes, countStyle: style, language: "ru").hasSuffix("ГБ"))
        }
    }

    func testLanguageFallbackAndCatalog() {
        XCTAssertEqual(AppLanguage.resolve("system", preferred: ["ru-RU"]), "ru")
        XCTAssertEqual(AppLanguage.resolve("system", preferred: ["de-DE", "ru"]), "en")
        XCTAssertEqual(AppLanguage.resolve("en", preferred: ["ru"]), "en")
        XCTAssertEqual(AppLanguage.resolve("ru", preferred: ["en"]), "ru")
        XCTAssertEqual(AppLanguage.translation("Files", language: "ru"), "Файлы")
        XCTAssertEqual(AppLanguage.translation("Files", language: "en"), "Files")
        XCTAssertEqual(AppLanguage.translation("Cancel (alternate)", language: "en"), "Cancel")
        XCTAssertTrue(L("Terminal %@", "%@/file").hasSuffix("%@/file"))
    }

    func testDeviceAuthorizationExpiresWithoutSlidingAndNeverCrossesProfiles() {
        let now = ContinuousClock.now
        let first = UUID(), other = UUID()
        var lease = DeviceAuthorizationLease()
        XCTAssertFalse(lease.allows(first, at: now))
        lease.approve(first, at: now)
        XCTAssertTrue(lease.allows(first, at: now.advanced(by: .seconds(60))))
        XCTAssertFalse(lease.allows(other, at: now))
        XCTAssertTrue(lease.allows(first, at: now.advanced(by: .seconds(1799))))
        XCTAssertFalse(lease.allows(first, at: now.advanced(by: .seconds(1800))))
        lease.invalidate()
        XCTAssertFalse(lease.allows(first, at: now))
        XCTAssertFalse(DeviceAuthorizationLease().allows(first, at: now))
    }

    @MainActor
    func testRememberDeviceAuthorizationPreferenceIsScopedAndCanBeDisabled() {
        let id = UUID()
        let key = "device.\(id.uuidString.lowercased()).connection.rememberAuthorization"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let model = ConnectionModel(deviceID: id, legacyStorage: false)
        XCTAssertTrue(model.remembersDeviceAuthorization)
        model.setRemembersDeviceAuthorization(false)
        XCTAssertFalse(model.remembersDeviceAuthorization)
        XCTAssertFalse(ConnectionModel(deviceID: id, legacyStorage: false).remembersDeviceAuthorization)
        XCTAssertTrue(ConnectionModel(deviceID: UUID(), legacyStorage: false).remembersDeviceAuthorization)
    }

    func testWidgetFreshnessAndBoundedData() throws {
        let now=Date()
        let value=ConnectionWidgetSnapshot(name:"Fixture Mac",phase:"connected",confirmedAt:now)
        XCTAssertTrue(value.valid);XCTAssertTrue(value.fresh(at:now.addingTimeInterval(29)))
        XCTAssertFalse(value.fresh(at:now.addingTimeInterval(30)))
        XCTAssertFalse(value.fresh(at:now.addingTimeInterval(-1)))
        var paused=value;paused.phase="paused";XCTAssertFalse(paused.fresh(at:now))
        paused.name="bad\nname";XCTAssertFalse(paused.valid)
        XCTAssertLessThan(try JSONEncoder().encode(value).count,2048)
    }
    func testHistorySummaryWeightsSamplesAndOmitsInvalidPoints() throws {
        let points=[NumericSeriesPoint(timestamp_ms:1,resolution_seconds:30,minimum:10,average:10,maximum:10,samples:1),NumericSeriesPoint(timestamp_ms:2,resolution_seconds:30,minimum:30,average:30,maximum:30,samples:3)]
        XCTAssertEqual(NumericSeriesSummary.average(points),25)
        XCTAssertNil(NumericSeriesSummary.average([]))
        let invalid=NumericSeriesPoint(timestamp_ms:3,resolution_seconds:30,minimum:100,average:10,maximum:30,samples:0)
        XCTAssertFalse(invalid.valid)
        XCTAssertEqual(NumericSeriesSummary.average(points+[invalid]),25)
        XCTAssertEqual(NumericSeriesSummary.csv(points).split(separator:"\n").count,3)
    }
    @MainActor
    func testLiveActivityCPUUsesOnlyFreshMeasuredSnapshots() throws {
        let now=Date()
        let data=try JSONSerialization.data(withJSONObject:["version":1,"timestamp_ms":UInt64(now.timeIntervalSince1970*1000),"cpu":["total":["user":10,"system":5,"idle":85,"busy":15],"cores":[]]])
        let sample=try JSONDecoder().decode(SystemMetrics.self,from:data)
        let value=ConnectionActivityController.content(name:"Fixture",status:"connected",resuming:false,confirmed:now,sample:sample)
        XCTAssertEqual(value.cpuPercent,15)
        XCTAssertNotNil(value.metricAt)
        XCTAssertEqual(value.metricLabel,"CPU 15%")
        let disconnected=ConnectionActivityController.content(name:"Fixture",status:"disconnected",resuming:true,confirmed:now,sample:sample)
        XCTAssertNil(disconnected.metricLabel)
        let absent=ConnectionActivityController.content(name:"Fixture",status:"connected",resuming:false,confirmed:now)
        XCTAssertNil(absent.cpuPercent)
    }
    @MainActor
    func testTransportLabelUsesObservedRouteRatherThanSavedLANPreference() throws {
        let model = ConnectionModel(deviceID:UUID(),legacyStorage:false)
        model.profile.direct_address = "192.168.0.6:19231"; model.profile.relay_fallback = true
        XCTAssertEqual(model.confirmedTransportLabel,(AppLanguage.current == "ru" ? "Нет активного подключения" : "No active connection"))
        model.status = "connected"
        XCTAssertEqual(model.confirmedTransportLabel,(AppLanguage.current == "ru" ? "Определяем маршрут…" : "Checking route…"))
        func observation(_ direct:Bool) throws -> ConnectionObservation {
            let object:[String:Any] = ["direct":direct,"received_bytes":0,"sent_bytes":0,"reconnects":0,"network_errors":0,"recovery_ms":0,"active_tasks":0]
            return try JSONDecoder().decode(ConnectionObservation.self,from:JSONSerialization.data(withJSONObject:object))
        }
        model.connectionObservation = try observation(false)
        XCTAssertEqual(model.confirmedTransportLabel,"Relay → SSH","Saved LAN-first mode must not masquerade as an actual LAN connection")
        model.connectionObservation = try observation(true)
        XCTAssertEqual(model.confirmedTransportLabel,"LAN → SSH")
        model.status = "reconnecting"
        XCTAssertEqual(model.confirmedTransportLabel,(AppLanguage.current == "ru" ? "Нет активного подключения" : "No active connection"),"Old route observations must not look live after loss")
    }
    @MainActor
    func testPlatformLabelsAndNativeToolsAreScopedToTheComputer() throws {
        let mac=ConnectionModel()
        let ubuntu=ConnectionModel(deviceID:UUID(),legacyStorage:false,displayName:"Ubuntu")
        XCTAssertEqual(mac.hostSystemName,"macOS")
        XCTAssertEqual(ubuntu.hostPlatform,.unknown)
        ubuntu.profile.host_fingerprint="SHA256:"+String(repeating:"A",count:43)
        ubuntu.profile.host_platform="linux";ubuntu.profile.host_platform_pin=ubuntu.profile.host_fingerprint
        XCTAssertEqual(ubuntu.hostSystemName,"Linux")
        XCTAssertFalse(ubuntu.hasNativeMacTools)
        XCTAssertTrue(mac.hasNativeMacTools)
        XCTAssertEqual(ubuntu.displayName,"Ubuntu")
        XCTAssertEqual(ZTool.processes.title,(AppLanguage.current == "ru" ? "Процессы" : "Processes"))
        XCTAssertEqual(ZTool.processes.rawValue,"Процессы Mac","Existing favorites IDs must stay compatible")
        let restored=try JSONDecoder().decode(ClientProfile.self,from:JSONEncoder().encode(ubuntu.profile))
        XCTAssertEqual(restored.host_platform,"linux")
        ubuntu.profile.host_fingerprint="SHA256:"+String(repeating:"B",count:43)
        XCTAssertEqual(ubuntu.hostPlatform,.unknown,"Metadata from another SSH pin was reused")
    }
    @MainActor
    func testIdentityReuseKeepsOriginalProfileAndRequiresEmptyDestination() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated keychain fixture is Simulator-only")
        #else
        let source=ConnectionModel(deviceID:UUID(),legacyStorage:false)
        let destination=ConnectionModel(deviceID:UUID(),legacyStorage:false)
        defer{for model in [source,destination] {for key in ["identity","client","terminal-layout"] {try? KeychainStore.delete(account:model.scopedStorage(key))}}}
        await source.generateIdentity()
        let original=try KeychainStore.load(account:source.scopedStorage("client"))
        destination.reusePhoneIdentity(identityAccount:source.scopedStorage("identity"),profileAccount:source.scopedStorage("client"))
        XCTAssertNil(destination.error);XCTAssertEqual(destination.publicKey,source.publicKey)
        XCTAssertFalse(destination.profile.private_key.isEmpty)
        XCTAssertEqual(try KeychainStore.load(account:source.scopedStorage("client")),original)
        destination.profile.private_key="already-present"
        destination.reusePhoneIdentity(identityAccount:source.scopedStorage("identity"),profileAccount:source.scopedStorage("client"))
        XCTAssertEqual(destination.profile.private_key,"already-present","Existing identity was replaced")
        #endif
    }
    func testDirectEndpointRejectsPublicNamesWildcardsAndKeepsLegacyProfile() throws {
        for value in ["192.168.1.20:19231","10.0.0.1:22","127.0.0.1:1","[fd12::1]:22","[::1]:22"] {XCTAssertTrue(DirectEndpoint.valid(value),value)}
        for value in ["example.com:22","8.8.8.8:22","0.0.0.0:22","[::]:22","[::ffff:8.8.8.8]:22","192.168.1.20:0","10.0.0.1:65536"] {XCTAssertFalse(DirectEndpoint.valid(value),value)}
        let original=ClientProfile()
        let data=try JSONEncoder().encode(original)
        XCTAssertNil(try JSONDecoder().decode(ClientProfile.self,from:data).direct_address)
    }
    func testHostInformationRejectsInvalidMetadataAndUnknownCapabilitiesDoNotGrantAccess() {
        let fields:[String:Any]=["version":1,"device_id":String(repeating:"a",count:32),"operating_system":"macos","binary_architecture":"aarch64","host_version":"0.1.0","protocol_min":1,"protocol_max":1,"capabilities":["monitor.native.v1","future.capability.v1"]]
        func parse(_ fields:[String:Any])->HostInformation? {HostInformation.parse(String(decoding:try! JSONSerialization.data(withJSONObject:fields),as:UTF8.self))}
        let info=parse(fields);XCTAssertNotNil(info)
        XCTAssertTrue(info!.supports("monitor.native.v1"));XCTAssertFalse(info!.supports("files.write.v1"))
        var bad=fields;bad["device_id"]="../other";XCTAssertNil(parse(bad))
        bad=fields;bad["protocol_min"]=2;bad["protocol_max"]=2;XCTAssertNil(parse(bad))
        bad=fields;bad["capabilities"]=["monitor.native.v1","monitor.native.v1"];XCTAssertNil(parse(bad))
        bad=fields;bad["host_version"]=String(repeating:"v",count:49);XCTAssertNil(parse(bad))
    }
    @MainActor
    func testLocalLiveActivityLifecycleUsesRealActivityKit() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated ActivityKit fixture is Simulator-only")
        #else
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {throw XCTSkip("Live Activities disabled by Simulator system")}
        let controller=ConnectionActivityController()
        let model=ConnectionModel(deviceID:UUID(),legacyStorage:false,displayName:"Activity fixture")
        model.status="connected";model.connectionObservationDate=Date()
        controller.start(model)
        defer {controller.stop()}
        XCTAssertNil(controller.error)
        XCTAssertEqual(controller.deviceID,model.deviceID)
        for _ in 0..<20 {
            if Activity<ConnectionActivityAttributes>.activities.contains(where:{$0.attributes.deviceID==model.deviceID}) {break}
            try await Task.sleep(for:.milliseconds(50))
        }
        let current=try XCTUnwrap(Activity<ConnectionActivityAttributes>.activities.first{$0.attributes.deviceID==model.deviceID})
        XCTAssertEqual(current.content.state.phase,"connected")
        XCTAssertLessThan(try JSONEncoder().encode(current.content.state).count,512)
        model.status="reconnecting"
        for _ in 0..<20 where current.content.state.phase != "reconnecting" {try await Task.sleep(for:.milliseconds(50))}
        XCTAssertEqual(current.content.state.phase,"reconnecting")
        controller.stop()
        for _ in 0..<20 where controller.deviceID != nil {try await Task.sleep(for:.milliseconds(50))}
        XCTAssertNil(controller.deviceID)
        let paused=ConnectionActivityController.content(name:"Fixture",status:"disconnected",resuming:true,confirmed:Date())
        XCTAssertEqual(paused.phase,"paused");XCTAssertFalse(paused.live)
        #endif
    }
    @MainActor
    func testHiddenTerminalConsumesOutputAndReleasesRenderer() async throws {
        let model=ConnectionModel(deviceID:UUID(),legacyStorage:false)
        var tab:TerminalSession?=TerminalSession(TerminalDefinition(id:0,name:"fixture"))
        weak var releasedTab:TerminalSession?
        releasedTab=tab
        weak var releasedRenderer:GuardedTerminalView?
        autoreleasepool {
            let terminal=TerminalPane.prepareRenderer(model:model,tab:tab!)
            let coordinator=tab!.rendererCoordinator!
            releasedRenderer=terminal
            // Same teardown used when SwiftUI removes the Terminal tab.
            TerminalPane.dismantleUIView(terminal,coordinator:coordinator)
            let chunk=Data((String(repeating:"output ",count:100)+"\r\n").utf8)
            for _ in 0..<400 {XCTAssertTrue(tab!.receive(chunk),"Hidden output closed the session")}
            XCTAssertTrue(tab!.renderer === terminal)
        }
        tab=nil
        try await Task.sleep(for:.milliseconds(100)) // Drain SwiftTerm queued UIKit updates.
        XCTAssertNil(releasedTab,"Renderer delegate retained the PTY")
        XCTAssertNil(releasedRenderer,"Hidden display link leaked its renderer")
    }
    @MainActor
    func testHomeAndDetailMonitoringShareOneRequestedSubscription() {
        let model=ConnectionModel(deviceID:UUID(),legacyStorage:false)
        model.observeHome(true);XCTAssertTrue(model.requestedMonitorMode=="home")
        model.setSystemMonitorMode("live");model.observeSystem(true)
        model.observeHome(false);XCTAssertTrue(model.requestedMonitorMode=="live","Leaving home cancelled the detail consumer")
        model.observeHome(true);model.observeSystem(false)
        XCTAssertTrue(model.requestedMonitorMode=="home","Closing detail lost the visible home consumer")
        model.observeFleet(true);model.observeHome(false)
        XCTAssertEqual(model.requestedMonitorMode,"home","Fleet lost its shared consumer when Home disappeared")
        model.observeSystem(true);model.observeFleet(false)
        XCTAssertEqual(model.requestedMonitorMode,"live","Closing Fleet stopped another visible consumer")
        model.observeSystem(false);XCTAssertNil(model.requestedMonitorMode)
    }
    @MainActor
    func testDeviceHubSwitchKeepsIndependentModelAndPersistsSelection() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated hub storage uses Simulator only")
        #else
        let account="test.device-hub."+UUID().uuidString
        let hub=DeviceHub(storageAccount:account)
        let legacy=hub.selectedRecord.id
        hub.add(name:"Fixture A",group:"Tests");let first=hub.activeModel;let firstID=first.deviceID
        first.profile.username="fixture-A";first.save()
        hub.add(name:"Fixture B",group:"Tests");let second=hub.activeModel
        second.profile.username="fixture-B";second.save()
        defer {
            for model in [first,second] {
                for key in ["client","identity","terminal-layout"] {try? KeychainStore.delete(account:model.scopedStorage(key))}
                for key in ["connection.automatic","connection.autoPaused","connection.history.v1"] {UserDefaults.standard.removeObject(forKey:model.scopedStorage(key))}
            }
            try? KeychainStore.delete(account:account)
        }
        hub.select(firstID)
        XCTAssertTrue(hub.activeModel === first,"Switch replaced the live model")
        XCTAssertTrue(first.profile.username=="fixture-A" && second.profile.username=="fixture-B")
        XCTAssertTrue(hub.registry.devices.filter(\.legacyStorage).map(\.id)==[legacy])
        let restored=DeviceHub(storageAccount:account)
        XCTAssertTrue(restored.selectedRecord.id==firstID)
        XCTAssertTrue(restored.activeModel.profile.username=="fixture-A")
        #endif
    }
    @MainActor
    func testDeviceAuthenticationQueueCancellationAndRegistryValidation() async throws {
        let owner=UUID(),waiting=UUID(),third=UUID()
        let acquired=await DeviceAuthenticationQueue.acquire(owner);XCTAssertTrue(acquired)
        let blocked=Task{@MainActor in await DeviceAuthenticationQueue.acquire(waiting)}
        await Task.yield();blocked.cancel()
        let cancelled=await blocked.value;XCTAssertFalse(cancelled)
        DeviceAuthenticationQueue.release(owner)
        let acquiredNext=await DeviceAuthenticationQueue.acquire(third);XCTAssertTrue(acquiredNext)
        DeviceAuthenticationQueue.release(third)
        let record=DeviceRecord(id:UUID(),name:"Fixture",group:"Group",legacyStorage:true)
        XCTAssertTrue(DeviceRegistry(selected:record.id,devices:[record]).valid)
        XCTAssertFalse(DeviceRegistry(selected:record.id,devices:[record,record]).valid)
        let other=DeviceRecord(id:UUID(),name:"Other",group:"",legacyStorage:true)
        XCTAssertFalse(DeviceRegistry(selected:record.id,devices:[record,other]).valid,"Two legacy profiles would share credentials")
    }
    @MainActor
    func testIndependentDeviceProfilesKeepLegacyCredentialsAndTabs() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated profile test uses Simulator Keychain only")
        #else
        let before=try KeychainStore.load(account:"client")
        let firstID=UUID(),secondID=UUID()
        let first=ConnectionModel(deviceID:firstID,legacyStorage:false)
        let second=ConnectionModel(deviceID:secondID,legacyStorage:false)
        defer {
            for model in [first,second] {
                for key in ["client","identity","terminal-layout"] {try? KeychainStore.delete(account:model.scopedStorage(key))}
                for key in ["connection.automatic","connection.autoPaused","connection.history.v1"] {UserDefaults.standard.removeObject(forKey:model.scopedStorage(key))}
            }
        }
        XCTAssertNotEqual(first.scopedStorage("client"),second.scopedStorage("client"))
        first.profile.username="fixture-first";first.save()
        second.profile.username="fixture-second";second.save()
        let restored=ConnectionModel(deviceID:firstID,legacyStorage:false);restored.load()
        XCTAssertTrue(restored.profile.username=="fixture-first")
        XCTAssertTrue(second.profile.username=="fixture-second")
        XCTAssertTrue(try KeychainStore.load(account:"client")==before,"Legacy credentials changed")
        XCTAssertTrue(ConnectionModel().scopedStorage("client")=="client","Legacy namespace migrated destructively")
        #endif
    }
    @MainActor
    func testRealEmulatorQueriesDoNotLeakXTVERSIONOrReplay() throws {
        let view=GuardedTerminalView(frame:.zero)
        var responses=[Data]()
        view.onReply={responses.append($0)}
        // Request and response split across frames: actual SwiftTerm parser.
        view.feed(byteArray:Array("\u{1b}[>".utf8)[...])
        view.feed(byteArray:Array("q".utf8)[...])
        XCTAssertTrue(responses.isEmpty,"XTVERSION identity leaked into shell")
        view.feed(byteArray:Array("\u{1b}[6n".utf8)[...])
        XCTAssertTrue(responses.contains{String(decoding:$0,as:UTF8.self).hasSuffix("R")},"Live DSR reply was lost")
        responses.removeAll();view.replaying=true
        view.feed(byteArray:Array("\u{1b}[c\u{1b}[6n".utf8)[...])
        XCTAssertTrue(responses.isEmpty,"Buffered queries replayed input")
        view.replaying=false
        view.feed(byteArray:Array("\u{1b}[c".utf8)[...])
        XCTAssertFalse(responses.isEmpty,"Live DA capability negotiation broken")
        XCTAssertTrue(TerminalReplyPolicy.permits(Data("\u{1b}[<0;4;3M".utf8),replay:false),"Mouse report rejected")
    }
    @MainActor
    func testStatusRedrawsWhenCoreModelChangesWithoutReplacingView() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated UI observation regression test runs on Simulator only.")
        #else
        // Fixture state changes live only in this test bundle; no network,
        // credentials, production launch arguments or fake server are used.
        let model = ConnectionModel()
        let root = ViewThatFits(in: .horizontal) {
            HStack { ZStatus(model: model); Spacer() }
            VStack { ZStatus(model: model) }
        }.padding(20).background(Color.white)
        let controller = UIHostingController(rootView: root)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(300))
        let disconnected = snapshot(controller.view)
        model.status = "connected"
        try await Task.sleep(for: .milliseconds(300))
        let connected = snapshot(controller.view)
        XCTAssertNotEqual(disconnected.pngData(), connected.pngData(), "Status chip stayed disconnected after the same model published connected")
        let attachment = XCTAttachment(image: connected); attachment.name = "status-connected"; attachment.lifetime = .keepAlways; add(attachment)
        model.status = "reconnecting"
        try await Task.sleep(for: .milliseconds(300))
        let reconnecting = snapshot(controller.view)
        XCTAssertNotEqual(connected.pngData(), reconnecting.pngData(), "Status chip stayed connected after reconnect started")
        #endif
    }
    @MainActor
    private func snapshot(_ view: UIView) -> UIImage {
        view.layoutIfNeeded()
        return UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }
}


extension StatusObservationTests {
    @MainActor
    func testBoundedWebKitConsoleHasNoNativeBridge() async throws {
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(source:DevToolsScript.install,injectionTime:.atDocumentStart,forMainFrameOnly:true))
        let view=WKWebView(frame:CGRect(x:0,y:0,width:320,height:480),configuration:config)
        defer {view.stopLoading()}
        view.loadHTMLString("<html><body><p>Fixture</p><script>for(let i=0;i<200;i++) console.log('line-'+i); console.warn({password:'NEVER_SERIALIZE_OBJECT'});</script></body></html>",baseURL:nil)
        var snapshot:[String:Any]?
        for _ in 0..<50 {
            if let value=try? await view.evaluateJavaScript("window.__zvyazDevToolsSnapshot && window.__zvyazDevToolsSnapshot()") as? [String:Any] {snapshot=value;break}
            try await Task.sleep(for:.milliseconds(100))
        }
        let value=try XCTUnwrap(snapshot)
        let text=try XCTUnwrap(value["console"] as? String)
        XCTAssertEqual(text.split(separator:"\n").count,128)
        XCTAssertTrue(text.contains("line-199"))
        XCTAssertTrue(text.contains("[object]"))
        XCTAssertFalse(text.contains("NEVER_SERIALIZE_OBJECT"))
        XCTAssertNotNil(value["summary"] as? String)
        let bridge=try await view.evaluateJavaScript("typeof window.webkit?.messageHandlers?.zvyaz") as? String
        XCTAssertEqual(bridge,"undefined")
        _ = try await view.evaluateJavaScript("window.__zvyazDevToolsClear()")
        let cleared=try await view.evaluateJavaScript("window.__zvyazDevToolsSnapshot().console") as? String
        XCTAssertEqual(cleared,"")
    }
}


extension StatusObservationTests {
    @MainActor
    func testWorkspaceArchiveUsesRealKeychainRoundtrip() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated Keychain fixture is Simulator-only.")
        #else
        let account="test.workspace."+UUID().uuidString
        defer {try? KeychainStore.delete(account:account)}
        let record=WorkspaceRecord(title:"Test fixture",terminal:"isolated_tab",port:8000,note:"Offline note")
        let archive=WorkspaceArchive(route:"fixture",host:"fixture",user:"fixture",records:[record])
        XCTAssertTrue(archive.valid)
        try KeychainStore.save(JSONEncoder().encode(archive),account:account)
        let data=try XCTUnwrap(KeychainStore.load(account:account))
        let read=try JSONDecoder().decode(WorkspaceArchive.self,from:data)
        XCTAssertEqual(read.records,[record])
        try KeychainStore.delete(account:account)
        XCTAssertNil(try KeychainStore.load(account:account))
        #endif
    }
}

extension StatusObservationTests {
    @MainActor
    func testLinuxVisualMetricsPreserveUnknownsAndRenderRecordedHistory() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated visual fixture belongs only to Simulator test bundle")
        #else
        let text=#"{"version":1,"cpu_percent":24.0,"cores":[18.0,30.0],"memory_total":8589934592,"memory_available":5368709120,"memory_cached":1073741824,"swap_total":2147483648,"swap_free":2147483648,"disk_total":128849018880,"disk_used":42949672960,"disk_available":80530636800,"load":[0.42,0.3,0.2],"uptime_seconds":100000,"interfaces":[{"name":"eth0","received":1000000,"sent":500000,"receive_per_second":1024,"send_per_second":2048}]}"#
        let point=try XCTUnwrap(LinuxMetrics.parse(text))
        XCTAssertEqual(point.memoryPercent,37.5)
        XCTAssertEqual(point.diskPercent ?? 0,100.0/3,accuracy:0.01)
        XCTAssertNil(LinuxMetrics.parse(text.replacingOccurrences(of:"24.0",with:"124.0")))
        XCTAssertNil(LinuxMetrics.parse("{}"))
        let unknown=try XCTUnwrap(LinuxMetrics.parse(text.replacingOccurrences(of:"\"cpu_percent\":24.0",with:"\"cpu_percent\":null")))
        XCTAssertNil(unknown.cpu_percent)
        let model=ConnectionModel(deviceID:UUID(),legacyStorage:false,displayName:"Ubuntu · test fixture")
        var first=point;first.date=Date().addingTimeInterval(-5)
        model.linuxSamples=[first,point]
        let root=NavigationStack{LinuxSystemView(model:model)}.preferredColorScheme(.dark)
        let controller=UIHostingController(rootView:root)
        let scene=try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first)
        let window=UIWindow(windowScene:scene);window.rootViewController=controller;window.makeKeyAndVisible()
        defer {window.isHidden=true;window.rootViewController=nil}
        try await Task.sleep(for:.milliseconds(500))
        let attachment=XCTAttachment(image:snapshot(controller.view));attachment.name="linux-visual-recorded-fixture-dark";attachment.lifetime = .keepAlways;add(attachment)
        XCTAssertEqual(model.linuxSamples.count,2,"Disconnected visual fixture must never collect synthetic samples")
        #endif
    }
}

extension StatusObservationTests {
    @MainActor
    func testScreenPreviewRejectsDimensionSubstitutionAndClearsOnClose() throws {
        let format=UIGraphicsImageRendererFormat();format.scale=1
        let image=UIGraphicsImageRenderer(size:CGSize(width:32,height:16),format:format).image{context in UIColor.blue.setFill();context.fill(CGRect(x:0,y:0,width:32,height:16))}
        let data=try XCTUnwrap(image.jpegData(compressionQuality:0.4))
        var object:[String:Any]=["version":1,"width":32,"height":16,"timestamp_ms":UInt64(Date().timeIntervalSince1970*1000),"jpeg":data.base64EncodedString()]
        func encoded() throws->String {String(decoding:try JSONSerialization.data(withJSONObject:object),as:UTF8.self)}
        let frame=try XCTUnwrap(ScreenPreviewFrame.parse(try encoded()))
        XCTAssertEqual(frame.width,32);XCTAssertEqual(frame.height,16)
        object["width"]=33;XCTAssertNil(ScreenPreviewFrame.parse(try encoded()))
        object["width"]=32;object["error"]="owner_disabled";XCTAssertNil(ScreenPreviewFrame.parse(try encoded()))
        let model=ConnectionModel(deviceID:UUID(),legacyStorage:false)
        model.screenPreviewFrame=frame;model.cancelScreenPreview();XCTAssertNil(model.screenPreviewFrame);XCTAssertFalse(model.screenPreviewBusy)
    }
}

extension StatusObservationTests {
    @MainActor
    func testNativeMemoryPresentationKeepsUnknownPressureAndTechnicalCountersSeparate() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated native memory presentation fixture runs only in Simulator")
        #else
        let object:[String:Any]=["version":1,"timestamp_ms":UInt64(Date().timeIntervalSince1970*1000),"memory":["total_bytes":17179869184 as UInt64,"free_bytes":536870912 as UInt64,"active_bytes":4294967296 as UInt64,"inactive_bytes":4294967296 as UInt64,"wired_bytes":3221225472 as UInt64,"compressed_bytes":3221225472 as UInt64,"purgeable_bytes":134217728 as UInt64,"available_estimate_bytes":4831838208 as UInt64,"file_backed_bytes":2147483648 as UInt64,"swap":["total_bytes":6442450944 as UInt64,"used_bytes":3221225472 as UInt64,"available_bytes":3221225472 as UInt64,"encrypted":true]]]
        let point=try JSONDecoder().decode(SystemMetrics.self,from:JSONSerialization.data(withJSONObject:object))
        let memory=try XCTUnwrap(point.memory);XCTAssertNil(memory.pressure)
        let controller=UIHostingController(rootView:ScrollView{NativeMemoryPanel(memory:memory,samples:[point],live:false).padding(20)}.background(ZColor.canvas).preferredColorScheme(.dark))
        let scene=try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first);let window=UIWindow(windowScene:scene);window.rootViewController=controller;window.makeKeyAndVisible();defer{window.isHidden=true;window.rootViewController=nil}
        try await Task.sleep(for:.milliseconds(500))
        let attachment=XCTAttachment(image:snapshot(controller.view));attachment.name="native-memory-fixture-dark-unknown-pressure";attachment.lifetime = .keepAlways;add(attachment)
        XCTAssertNil(memory.pressure,"Presentation must never invent pressure from free RAM")
        #endif
    }
}

extension StatusObservationTests {
    @MainActor
    func testGitRepositorySettingIsScopedToDeviceAndPinnedHost() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated Keychain accounts are Simulator only")
        #else
        let first=ConnectionModel(deviceID:UUID(),legacyStorage:false),second=ConnectionModel(deviceID:UUID(),legacyStorage:false)
        first.profile.host_fingerprint="SHA256:"+String(repeating:"A",count:43);second.profile.host_fingerprint=first.profile.host_fingerprint
        defer{first.forgetGitPath();second.forgetGitPath()}
        XCTAssertTrue(first.rememberGitPath("/fixture/one"));XCTAssertTrue(second.savedGitPath().isEmpty)
        XCTAssertTrue(second.rememberGitPath("/fixture/two"));XCTAssertEqual(first.savedGitPath(),"/fixture/one")
        let original=first.profile.host_fingerprint;first.profile.host_fingerprint="SHA256:"+String(repeating:"B",count:43);XCTAssertTrue(first.savedGitPath().isEmpty);first.profile.host_fingerprint=original
        XCTAssertFalse(first.rememberGitPath("/fixture/../private"));XCTAssertEqual(first.savedGitPath(),"/fixture/one")
        first.forgetGitPath();XCTAssertEqual(second.savedGitPath(),"/fixture/two")
        #endif
    }
}


extension StatusObservationTests {
    func testGitAccessFailuresAreTypedAndNeverMasqueradeAsEmptyStatus() {
        for code in ["repository_not_allowed","host_access_unavailable","permission_denied"] {
            let report=GitReport.parse("{\"version\":1,\"kind\":\"status\",\"error_code\":\"\(code)\"}")
            XCTAssertEqual(report?.error_code,code);XCTAssertNil(report?.files);XCTAssertNil(report?.total_files)
        }
        XCTAssertNil(GitReport.parse("{\"version\":1,\"kind\":\"status\",\"error_code\":\"untrusted raw stderr\"}"))
        XCTAssertNil(GitReport.parse("{\"version\":1,\"kind\":\"status\"}"))
    }
}


extension StatusObservationTests {
    func testMemoryRecoveryNeedsFreshSortedSnapshotAndProtectsConnectionProcesses() throws {
        let now=Date()
        let row:[String:Any]=["pid":42,"name":"fixture","start_time_us":123,"rss_bytes":1024,"state":"sleeping"]
        var object:[String:Any]=["version":1,"timestamp_ms":UInt64(now.timeIntervalSince1970*1000),"observed_processes":1,"truncated":false,"processes":[row],"sort_order":"rss","protected_pids":[UInt32]()]
        func decode() throws -> NativeProcessInventory {try JSONDecoder().decode(NativeProcessInventory.self,from:JSONSerialization.data(withJSONObject:object))}
        var inventory=try decode();let process=try XCTUnwrap(inventory.processes.first)
        XCTAssertTrue(inventory.permitsMemoryAction(process,at:now))
        XCTAssertFalse(inventory.permitsMemoryAction(process,at:inventory.date.addingTimeInterval(60)))
        XCTAssertFalse(inventory.permitsMemoryAction(process,at:inventory.date.addingTimeInterval(-60)))
        object["protected_pids"]=[42];inventory=try decode()
        XCTAssertFalse(inventory.permitsMemoryAction(process,at:now))
        object["protected_pids"]=[99];XCTAssertFalse(try decode().isMemoryReview)
        object.removeValue(forKey:"sort_order");XCTAssertFalse(try decode().isMemoryReview)
        object["sort_order"]="rss";object["protected_pids"]=[UInt32]()
        var larger=row;larger["pid"]=43;larger["rss_bytes"]=2048;object["processes"]=[row,larger]
        XCTAssertFalse(try decode().isMemoryReview,"A CPU/PID page must never masquerade as top memory")
    }
    @MainActor
    func testOpeningMemoryRecoveryDoesNotTerminateOrInventProcesses() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Isolated presentation fixture belongs only to Simulator test bundle")
        #else
        let consent=UUID();var actions=0
        let root=MemoryRecoveryPanel(inventory:nil,connected:false,busy:false,consent:consent,message:nil,onRefresh:{actions+=1},onTerminate:{_,_ in actions+=1})
        let controller=UIHostingController(rootView:root.preferredColorScheme(.dark))
        let scene=try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first)
        let window=UIWindow(windowScene:scene);window.rootViewController=controller;window.makeKeyAndVisible()
        defer {window.isHidden=true;window.rootViewController=nil}
        try await Task.sleep(for:.milliseconds(500))
        let attachment=XCTAttachment(image:snapshot(controller.view));attachment.name="memory-recovery-empty-no-action";attachment.lifetime = .keepAlways;add(attachment)
        XCTAssertEqual(actions,0)
        #endif
    }
}

extension StatusObservationTests {
    @MainActor
    func testFilesCancelRejectsStaleResponsesAndKeepsNewRequest() async throws {
        let files = RemoteFilesController()
        var latest: UInt64?
        files.send = { command in
            if let request = command["request"] as? [String: Any] { latest = request["id"] as? UInt64 }
            return true
        }
        files.list(".")
        for _ in 0..<100 where latest == nil { await Task.yield() }
        let old = try XCTUnwrap(latest)
        files.cancel()
        XCTAssertFalse(files.busy)
        latest = nil
        files.list("/")
        for _ in 0..<100 where latest == nil { await Task.yield() }
        let current = try XCTUnwrap(latest)
        XCTAssertNotEqual(current, old)
        files.receive(RemoteFileResponse(id: old, kind: "list", path: "/stale", entries: [], truncated: false, offset: 0, size: 0, data: nil, error: nil))
        XCTAssertEqual(files.path, ".")
        files.receive(RemoteFileResponse(id: current, kind: "list", path: "/", entries: [], truncated: true, offset: 0, size: 0, data: nil, error: nil))
        for _ in 0..<100 where files.busy { await Task.yield() }
        XCTAssertEqual(files.path, "/")
        XCTAssertTrue(files.hasDirectory)
        XCTAssertTrue(files.truncated)
        XCTAssertFalse(files.busy)
        files.cancel()
    }

    func testFilesLocalDestinationRejectsTraversalAndStreamsBytes() async throws {
        for name in ["..", ".", "a/b", "a\\b", "\nfile", ""] { XCTAssertFalse(LocalTransferFile.validName(name)) }
        XCTAssertTrue(LocalTransferFile.validName("file 'quoted'.txt"))
        let file = LocalTransferFile()
        let url = try await file.openDestination(name: "test.bin")
        let data = Data(repeating: 42, count: 16384)
        try await file.write(data)
        try await file.write(Data([1, 2, 3]))
        try await file.close()
        XCTAssertEqual(try Data(contentsOf: url), data + Data([1, 2, 3]))
        await file.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}


extension StatusObservationTests {
    func testUploadedFileLocationIsExplicitAndIndependentOfCurrentFolder() {
        let file = UploadedRemoteFile(name: "report.txt", directory: "/Users/example/Documents", size: 12)
        XCTAssertEqual(file.path, "/Users/example/Documents/report.txt")
        XCTAssertEqual(UploadedRemoteFile(name: "root.txt", directory: "/", size: 0).path, "/root.txt")
    }
}

extension StatusObservationTests {
    @MainActor
    func testDownloadUploadedFileUsesItsOriginalFolder() async throws {
        let files = RemoteFilesController()
        files.path = "/another-folder"
        files.uploaded = UploadedRemoteFile(name: "sent.txt", directory: "/original-folder", size: 0)
        var operation: [String: Any]?
        files.send = { command in
            if let request = command["request"] as? [String: Any] { operation = request["operation"] as? [String: Any] }
            return true
        }
        files.fetchUploaded()
        for _ in 0..<100 where operation == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(operation?["op"] as? String, "download")
        XCTAssertEqual(operation?["path"] as? String, "/original-folder/sent.txt")
        files.cancel()
        XCTAssertFalse(files.busy)
    }
}

final class ConnectionNoticeTests: XCTestCase {
    func testRussianNotices() {
        XCTAssertEqual(ConnectionNotice.message("transport Tls: Certificate"), (AppLanguage.current == "ru" ? "Не удалось проверить сертификат сервера." : "Couldn’t verify the server certificate."))
        XCTAssertEqual(ConnectionNotice.message("SSH channel operation timed out"), (AppLanguage.current == "ru" ? "Терминал не ответил вовремя." : "The terminal didn’t respond in time."))
        for kind in ["Network","Timeout","Busy","Closed","TlsAlert(AccessDenied)","Unauthorized","RateLimited","Protocol"] {
            XCTAssertNotEqual(ConnectionNotice.message("transport Stream: " + kind), ConnectionNotice.message(nil))
        }
        XCTAssertEqual(ConnectionNotice.message("unknown private detail"), ConnectionNotice.message(nil))
    }
}

#if targetEnvironment(simulator)
final class StabilizationTests: XCTestCase {
    func testStoredProfileLegacyMigrationAndStaleIdentity() throws {
        var profile = ClientProfile()
        profile.private_key = "isolated-fixture"
        let legacy = try JSONEncoder().encode(profile)
        let identity = DeviceIdentity(private_key: profile.private_key, public_key: "fixture")
        let matched = try StoredProfile.decode(legacy) { try JSONEncoder().encode(identity) }
        XCTAssertTrue(matched.publicKey == identity.public_key)
        let stale = try StoredProfile.decode(legacy) {
            try JSONEncoder().encode(DeviceIdentity(private_key: "other", public_key: "other"))
        }
        XCTAssertTrue(stale.publicKey.isEmpty)
        let migrated = try matched.encoded()
        let current = try StoredProfile.decode(migrated) { throw CocoaError(.fileReadUnknown) }
        XCTAssertTrue(current.publicKey == identity.public_key)
        let compatible = try JSONDecoder().decode(ClientProfile.self, from: migrated)
        XCTAssertTrue(compatible.private_key == profile.private_key)
    }

    @MainActor func testFailedRotationAndRestart() async throws {
        let id = UUID()
        var writes = 0
        let first = ConnectionModel(deviceID: id, legacyStorage: false) { data, account in
            writes += 1
            guard writes == 1 else { throw CocoaError(.fileWriteUnknown) }
            try KeychainStore.save(data, account: account)
        }
        defer { try? KeychainStore.delete(account: first.scopedStorage("client")) }
        await first.generateIdentity()
        let key = first.publicKey
        XCTAssertFalse(key.isEmpty)
        let before = first.profile.private_key
        await first.generateIdentity()
        XCTAssertEqual(writes, 2)
        XCTAssertNotNil(first.error)
        XCTAssertTrue(key == first.publicKey && before == first.profile.private_key)
        let restarted = ConnectionModel(deviceID: id, legacyStorage: false)
        restarted.load(allowAutomaticStartup: false)
        XCTAssertTrue(key == restarted.publicKey && before == restarted.profile.private_key)
    }

    @MainActor func testCancelRetryEndsWithSession() async throws {
        let files = RemoteFilesController()
        var attempts = 0
        files.send = { command in
            XCTAssertTrue(command["type"] as? String == "files_cancel")
            attempts += 1
            return attempts == 2
        }
        files.cancel()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(attempts, 2)
        files.cancel()
        files.connectionLost()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(attempts, 3)
    }
}
#endif
