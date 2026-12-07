import XCTest
import Foundation
import Darwin
@testable import ORIUMGit

final class GitAccessTests:XCTestCase {
    func testRootSSHIdentityUsesPublicKernelMetadataWithoutPrivilege() throws {
        XCTAssertNil(ORIUMGit.identity(0));XCTAssertFalse(ORIUMGit.trustedSSHAncestry(1))
        guard let value=ProcessInfo.processInfo.environment["ORIUM_TEST_ROOT_SSH_PID"],let pid=Int32(value) else{throw XCTSkip("Requires an existing owner-approved root SSH daemon PID")}
        XCTAssertEqual(ORIUMGit.identity(pid)?.uid,0)
        XCTAssertTrue(ORIUMGit.trustedSSHAncestry(pid))
    }
    func fixture() throws -> URL {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("orium-git-test-"+UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        try git(["init","-q",root.path]);try Data("one\n".utf8).write(to:root.appendingPathComponent("tracked"))
        try git(["-C",root.path,"add","tracked"])
        try git(["-C",root.path,"-c","user.name=Fixture","-c","user.email=fixture@example.test","commit","-q","-m","test"])
        return root
    }
    func git(_ args:[String])throws {let process=Process();process.executableURL=URL(fileURLWithPath:"/usr/bin/git");process.arguments=args;process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice;try process.run();process.waitUntilExit();XCTAssertEqual(process.terminationStatus,0)}
    func inspect(_ root:URL,_ query:[String:Any],cancelled:Bool=false)throws->[String:Any] {
        var pair:[Int32]=[0,0];XCTAssertEqual(socketpair(AF_UNIX,SOCK_STREAM,0,&pair),0);defer{Darwin.close(pair[0]);Darwin.close(pair[1])}
        let state=SocketState(listener:-1);if cancelled {state.cancel()}
        let data=GitRead.execute(try JSONSerialization.data(withJSONObject:query),roots:[try XCTUnwrap(Root(path:root.path))],client:pair[0],state:state)
        XCTAssertTrue(data.starts(with:Data(ORIUMGit.marker.utf8)))
        return try XCTUnwrap(JSONSerialization.jsonObject(with:data.dropFirst(ORIUMGit.marker.utf8.count)) as? [String:Any])
    }
    func testRealReadAndExplicitRootBoundary()throws {
        let root=try fixture();defer{try? FileManager.default.removeItem(at:root)}
        let index=try Data(contentsOf:root.appendingPathComponent(".git/index"))
        try Data("two\n".utf8).write(to:root.appendingPathComponent("tracked"))
        let status=try inspect(root,["path":root.path,"kind":"status"])
        let bytes=try XCTUnwrap(Data(base64Encoded:try XCTUnwrap(status["stdout"] as? String)))
        XCTAssertTrue(bytes.contains(0));XCTAssertTrue(String(decoding:bytes,as:UTF8.self).contains("tracked"))
        let history=try inspect(root,["path":root.path,"kind":"history"]);XCTAssertNotNil(history["stdout"])
        let diff=try inspect(root,["path":root.path,"kind":"diff","file":"tracked"]);XCTAssertTrue(String(decoding:try XCTUnwrap(Data(base64Encoded:try XCTUnwrap(diff["stdout"] as? String))),as:UTF8.self).contains("+two"))
        XCTAssertEqual(try Data(contentsOf:root.appendingPathComponent(".git/index")),index)
        XCTAssertEqual(try inspect(root,["path":root.deletingLastPathComponent().path,"kind":"status"])["error_code"] as? String,"repository_not_allowed")
        XCTAssertEqual(try inspect(root,["path":root.path,"kind":"diff","file":"../other"])["error_code"] as? String,"query_rejected")
        XCTAssertEqual(try inspect(root,["path":root.path,"kind":"push"])["error_code"] as? String,"repository_not_allowed")
        XCTAssertFalse(try XCTUnwrap(Root(path:root.path)).matches(root.path+"/.."))
    }
    func testFilterRefusalAndCancellation()throws {
        let root=try fixture();defer{try? FileManager.default.removeItem(at:root)}
        let marker=root.appendingPathComponent("forbidden")
        try git(["-C",root.path,"config","filter.fixture.clean","touch "+marker.path])
        let reply=try inspect(root,["path":root.path,"kind":"status"])
        XCTAssertEqual(Data(base64Encoded:try XCTUnwrap(reply["stdout"] as? String)),Data("@external_filters\0".utf8));XCTAssertFalse(FileManager.default.fileExists(atPath:marker.path))
        XCTAssertEqual(try inspect(root,["path":root.path,"kind":"history"],cancelled:true)["error_code"] as? String,"query_rejected")
        XCTAssertNil(Root(path:"/"))
        let link=root.appendingPathComponent("link");try FileManager.default.createSymbolicLink(at:link,withDestinationURL:root);XCTAssertNil(Root(path:link.path))
    }
    func testRenamedRootCannotKeepPermission()throws {
        let root=try fixture();defer{try? FileManager.default.removeItem(at:root)}
        let allowed=try XCTUnwrap(Root(path:root.path));let moved=root.appendingPathExtension("moved");defer{try? FileManager.default.removeItem(at:moved)}
        try FileManager.default.moveItem(at:root,to:moved);try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false);try FileManager.default.createDirectory(at:root.appendingPathComponent(".git"),withIntermediateDirectories:false)
        XCTAssertFalse(allowed.matches(root.path))
    }
}
