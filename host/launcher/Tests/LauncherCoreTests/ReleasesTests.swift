// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H2 and H9 without the network: a saved answer from GitHub's API (0.12.185's
// release as published, its sums file byte for byte), versions compared as
// numbers, and QEMU's version line read.

import LauncherCore
import XCTest

final class ReleasesTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!
        return try Data(contentsOf: url)
    }

    func testParsesTheRelease() throws {
        let r = try Releases.parse(try fixture("release-0.12.185.json"))
        XCTAssertEqual(r.tag, "v0.12.185")
        XCTAssertEqual(r.version, KosmosVersion("0.12.185"))
        XCTAssertEqual(r.kernel?.name, "kosmos-0.12.185-x86_64.bin")
        XCTAssertEqual(r.kernel?.size, 49_009_944)
        XCTAssertEqual(r.home?.name, "kosmos-0.12.185-home.img.gz")
        XCTAssertEqual(r.sums?.digest, "sha256:0d83a1868aed2c4944252c58f60c0eb24f29be80b398f49ff91d276f9cf5c3a4")
        XCTAssertEqual(r.newMachineBytes, 49_009_944 + 359_280_516 + 271)
        XCTAssertEqual(r.updateBytes, 49_009_944 + 271)
        XCTAssertFalse(r.hasPackages)
        XCTAssertEqual(r.noteItems, ["Remote Terminal, an SSH client in a window.",
                                     "Preferences' System page.",
                                     "Tracker draws before it lists a folder."])
        XCTAssertNotNil(r.published)
    }

    func testUnreadableAnswer() {
        XCTAssertThrowsError(try Releases.parse(Data("{\"message\":\"Not Found\"}".utf8)))
        XCTAssertThrowsError(try Releases.parse(Data(#"{"tag_name":"latest","assets":[]}"#.utf8)))
    }

    func testSums() throws {
        let sums = SHA256Sums(String(decoding: try fixture("SHA256SUMS"), as: UTF8.self))
        XCTAssertEqual(sums.byName.count, 3)
        XCTAssertEqual(sums["kosmos-0.12.185-x86_64.bin"],
                       "79a19d321476b454b681cca7dc0b20ed2a3133d7f5625d5ec27eb91baedbc56c")
        // The sums agree with GitHub's own digests in the same answer.
        let r = try Releases.parse(try fixture("release-0.12.185.json"))
        for a in r.assets where a.name != "SHA256SUMS" {
            XCTAssertEqual("sha256:" + sums[a.name]!, a.digest, a.name)
        }
        XCTAssertEqual(SHA256Sums("nonsense\n\(String(repeating: "a", count: 64)) *bin.img\n").byName,
                       ["bin.img": String(repeating: "a", count: 64)])
    }

    func testVersionsCompareAsNumbers() {
        let v = { KosmosVersion($0)! }
        XCTAssertLessThan(v("0.9.9"), v("0.10.0"))
        XCTAssertLessThan(v("v0.12.185"), v("0.12.205"))
        XCTAssertEqual(v("v1.2.3"), v("1.2.3"))
        XCTAssertEqual(v("1.2"), v("1.2.0"))
        XCTAssertNil(KosmosVersion("1.x"))
        XCTAssertNil(KosmosVersion(""))
    }

    func testQEMUVersionLine() {
        XCTAssertEqual(QEMULocator.parseVersion("QEMU emulator version 11.1.1\nCopyright (c) 2003-2026"),
                       KosmosVersion("11.1.1"))
        XCTAssertEqual(QEMULocator.parseVersion("QEMU emulator version 8.2.2 (Debian 1:8.2.2+ds-0ubuntu1)"),
                       KosmosVersion("8.2.2"))
        XCTAssertNil(QEMULocator.parseVersion("command not found"))
    }

    func testFindingQEMU() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("kl-qemu-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let brewDir = root.appendingPathComponent("brew"), old = root.appendingPathComponent("old"),
            new = root.appendingPathComponent("new")
        for d in [brewDir, old, new] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        func tool(_ dir: URL, _ name: String, _ out: String) throws {
            let u = dir.appendingPathComponent(name)
            try "#!/bin/sh\necho '\(out)'\n".write(to: u, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        }

        XCTAssertEqual(QEMULocator(folders: [], pathVariable: root.path).search(), .missing(brew: nil))
        try tool(brewDir, "brew", "Homebrew 5.0")
        XCTAssertEqual(QEMULocator(folders: [brewDir.path], pathVariable: "").search(),
                       .missing(brew: brewDir.appendingPathComponent("brew").path))

        try tool(old, "qemu-system-x86_64", "QEMU emulator version 6.2.0")
        try tool(new, "qemu-system-x86_64", "QEMU emulator version 11.1.1")
        let tooOld = QEMULocator(folders: [old.path], pathVariable: new.path).search()
        guard case .tooOld(let q) = tooOld else { return XCTFail("\(tooOld)") }
        XCTAssertEqual(q.version, KosmosVersion("6.2.0"))

        // The known folders first, then PATH, without repeats.
        let l = QEMULocator(folders: [new.path, old.path], pathVariable: "\(old.path):/usr/bin:\(new.path)")
        XCTAssertEqual(l.searchOrder, [new.path, old.path, "/usr/bin"])
        guard case .found(let f) = l.search() else { return XCTFail() }
        XCTAssertEqual(f.path, new.appendingPathComponent("qemu-system-x86_64").path)
    }

    func testThisMacsQEMUIsFoundIfInstalled() {
        // Says what it found; passes either way, since a machine without
        // QEMU is a case the window handles.
        print("this Mac: \(QEMULocator().search())")
    }
}
