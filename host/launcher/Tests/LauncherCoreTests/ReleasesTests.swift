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
        XCTAssertEqual(r.kernel(for: .x86_64)?.name, "kosmos-0.12.185-x86_64.bin")
        XCTAssertEqual(r.kernel(for: .x86_64)?.size, 49_009_944)
        XCTAssertEqual(r.home(for: .x86_64)?.name, "kosmos-0.12.185-home.img.gz")
        XCTAssertEqual(r.sums?.digest, "sha256:0d83a1868aed2c4944252c58f60c0eb24f29be80b398f49ff91d276f9cf5c3a4")
        XCTAssertEqual(r.newMachineBytes(for: .x86_64), 49_009_944 + 359_280_516 + 271)
        XCTAssertEqual(r.updateBytes(for: .x86_64), 49_009_944 + 271)
        // A release from before AArch64 was published: x86-64 only, and a
        // new machine is x86-64 on any Mac.
        XCTAssertNil(r.kernel(for: .aarch64))
        XCTAssertNil(r.home(for: .aarch64))
        XCTAssertEqual(r.architectures, [.x86_64])
        XCTAssertEqual(r.newMachineArchitecture(on: HostInfo(cpu: .arm64, memoryBytes: 8 << 30, cores: 8)), .x86_64)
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

    /// 0.12.185's answer with AArch64's two files added, as the release
    /// after 0.12.208 publishes them.
    func twoArchitectures() throws -> Release {
        var r = try Releases.parse(try fixture("release-0.12.185.json"))
        let base = URL(string: "https://example.invalid/")!
        r.assets += [
            ReleaseAsset(name: "kosmos-0.12.185-aarch64.elf", size: 40_000_000,
                         url: base.appendingPathComponent("kosmos-0.12.185-aarch64.elf"), digest: nil),
            ReleaseAsset(name: "kosmos-0.12.185-home-aarch64.img.gz", size: 300_000_000,
                         url: base.appendingPathComponent("kosmos-0.12.185-home-aarch64.img.gz"), digest: nil),
            ReleaseAsset(name: "run-kosmos-arm.sh", size: 3000,
                         url: base.appendingPathComponent("run-kosmos-arm.sh"), digest: nil),
        ]
        return r
    }

    func testEachArchitectureHasItsOwnFiles() throws {
        let r = try twoArchitectures()
        XCTAssertEqual(r.kernel(for: .aarch64)?.name, "kosmos-0.12.185-aarch64.elf")
        XCTAssertEqual(r.home(for: .aarch64)?.name, "kosmos-0.12.185-home-aarch64.img.gz")
        XCTAssertEqual(r.kernel(for: .x86_64)?.name, "kosmos-0.12.185-x86_64.bin")
        XCTAssertEqual(r.home(for: .x86_64)?.name, "kosmos-0.12.185-home.img.gz")
        XCTAssertEqual(r.architectures, [.x86_64, .aarch64])
        XCTAssertEqual(r.newMachineBytes(for: .aarch64), 40_000_000 + 300_000_000 + 271)
        XCTAssertEqual(r.updateBytes(for: .aarch64), 40_000_000 + 271)
        XCTAssertEqual(r.updateBytes(for: [.x86_64, .aarch64]), 49_009_944 + 40_000_000 + 271)
    }

    func testEssentialsComeWithAnUpdate() throws {
        func asset(_ n: String, _ size: Int64) -> ReleaseAsset {
            ReleaseAsset(name: n, size: size, url: URL(string: "https://example.org/\(n)")!, digest: nil)
        }
        let r = Release(tag: "v0.12.571", version: KosmosVersion("0.12.571")!, title: "", notes: "", published: nil,
                        assets: [asset("kosmos-0.12.571-x86_64.bin", 50), asset("kosmos-0.12.571-essentials-x86_64.zip", 115),
                                 asset("kosmos-0.12.571-aarch64.elf", 40), asset("kosmos-0.12.571-essentials-aarch64.zip", 110),
                                 asset("SHA256SUMS", 1)])
        XCTAssertEqual(r.updateFiles(for: [.aarch64]).map(\.name),
                       ["kosmos-0.12.571-aarch64.elf", "kosmos-0.12.571-essentials-aarch64.zip"])
        XCTAssertEqual(r.updateBytes(for: [.x86_64, .aarch64]), 50 + 115 + 40 + 110 + 1)
    }

    func testTheARMHomeIsNotTakenForTheX86One() throws {
        // Put first, so a matcher that took it would find it before the
        // x86-64 home.
        var r = try twoArchitectures()
        r.assets.sort { $0.name.contains("aarch64") && !$1.name.contains("aarch64") }
        XCTAssertEqual(r.assets.first?.name.contains("aarch64"), true)
        XCTAssertEqual(r.home(for: .x86_64)?.name, "kosmos-0.12.185-home.img.gz")
        XCTAssertEqual(r.kernel(for: .x86_64)?.name, "kosmos-0.12.185-x86_64.bin")
        // And an ARM-only release has no x86-64 home at all.
        r.assets.removeAll { $0.name.hasSuffix("-home.img.gz") }
        XCTAssertNil(r.home(for: .x86_64))
        XCTAssertNotNil(r.home(for: .aarch64))
    }

    func testANewMachineIsThisMacsOwnKind() throws {
        let r = try twoArchitectures()
        let appleSilicon = HostInfo(cpu: .arm64, memoryBytes: 8 << 30, cores: 8)
        let intel = HostInfo(cpu: .x86_64, memoryBytes: 8 << 30, cores: 4)
        XCTAssertEqual(r.newMachineArchitecture(on: appleSilicon), .aarch64)
        XCTAssertEqual(r.newMachineArchitecture(on: intel), .x86_64)
        XCTAssertFalse(appleSilicon.emulates(.aarch64))
        XCTAssertTrue(appleSilicon.emulates(.x86_64))
        XCTAssertFalse(intel.emulates(.x86_64))
        XCTAssertTrue(intel.emulates(.aarch64))
    }

}
