// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The machines on disk: made from a kernel and a gzipped disk (unpacked
// sparse), duplicated, renamed, and updated with /Home kept and the old
// kernel there to go back to.

import LauncherCore
import XCTest

final class StoreTests: XCTestCase {
    var root: URL!
    var store: Store!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kl-store-\(UUID().uuidString)")
        store = Store(places: Places(machines: root.appendingPathComponent("Machines"),
                                     cache: root.appendingPathComponent("Cache"),
                                     logs: root.appendingPathComponent("Logs")))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// A disk of 64 MB, mostly zeros, gzipped, and a kernel.
    func release(_ version: String) throws -> (kernel: URL, home: URL, raw: Data) {
        var raw = Data(count: 64 << 20)
        raw.replaceSubrange(0..<5, with: Data("KOSMO".utf8))
        raw.replaceSubrange((40 << 20)..<((40 << 20) + 3), with: Data("abc".utf8))
        let img = root.appendingPathComponent("home-\(version).img")
        try raw.write(to: img)
        let gz = Process()
        gz.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gz.arguments = ["-kf", img.path]
        try gz.run(); gz.waitUntilExit()
        let kernel = root.appendingPathComponent("kernel-\(version).bin")
        try Data("kernel \(version)".utf8).write(to: kernel)
        return (kernel, URL(fileURLWithPath: img.path + ".gz"), raw)
    }

    func testMakeAMachine() throws {
        let r = try release("0.12.185")
        var progressSeen = false
        let m = try store.create(settings: MachineSettings(name: "Everyday"), version: KosmosVersion("0.12.185"),
                                 kernel: r.kernel, homeGz: r.home) { _ in progressSeen = true }
        XCTAssertTrue(progressSeen)
        XCTAssertEqual(try Data(contentsOf: m.home), r.raw)
        XCTAssertEqual(m.diskBytes, 64 << 20)
        // Sparse: far less than 64 MB on the disk here.
        XCTAssertLessThan(m.diskBytesUsedHere ?? .max, 8 << 20)
        XCTAssertEqual(Unpack.gzipSize(r.home), 64 << 20)
        XCTAssertEqual(store.machines().map(\.name), ["Everyday"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: m.folder.path + ".making"))
    }

    func testNamesDuplicatesAndTheTrashFolderNames() throws {
        let r = try release("1.0.0")
        let a = try store.create(settings: MachineSettings(name: "A/B: test"), version: nil,
                                 kernel: r.kernel, homeGz: r.home)
        XCTAssertEqual(a.folder.lastPathComponent, "A-B- test")
        let b = try store.duplicate(a, as: "A/B: test")
        XCTAssertEqual(b.folder.lastPathComponent, "A-B- test 2")
        XCTAssertEqual(try Data(contentsOf: b.home), r.raw)
        let c = try store.rename(b, to: "Clean test")
        XCTAssertEqual(c.name, "Clean test")
        XCTAssertEqual(store.machines().map(\.name).sorted(), ["A/B: test", "Clean test"])
    }

    func testUpdateKeepsHomeAndCanGoBack() throws {
        let old = try release("0.12.185")
        let new = try release("0.12.205")
        var m = try store.create(settings: MachineSettings(name: "Everyday"), version: KosmosVersion("0.12.185"),
                                 kernel: old.kernel, homeGz: old.home)
        // Something of the person's own on /Home.
        let h = try FileHandle(forWritingTo: m.home)
        try h.seek(toOffset: 1 << 20); try h.write(contentsOf: Data("mine".utf8)); try h.close()
        let homeBefore = try Data(contentsOf: m.home)

        m = try store.update(m, kernel: new.kernel, version: KosmosVersion("0.12.205")!)
        XCTAssertEqual(try String(contentsOf: m.kernel, encoding: .utf8), "kernel 0.12.205")
        XCTAssertEqual(try String(contentsOf: m.previousKernel, encoding: .utf8), "kernel 0.12.185")
        XCTAssertEqual(m.record.version, KosmosVersion("0.12.205"))
        XCTAssertEqual(m.record.previousVersion, KosmosVersion("0.12.185"))
        XCTAssertTrue(m.canGoBack)
        XCTAssertEqual(try Data(contentsOf: m.home), homeBefore)

        let back = try store.goBack(m)
        XCTAssertEqual(try String(contentsOf: back.kernel, encoding: .utf8), "kernel 0.12.185")
        XCTAssertEqual(back.record.version, KosmosVersion("0.12.185"))
        XCTAssertFalse(back.canGoBack)
        XCTAssertEqual(try Data(contentsOf: back.home), homeBefore)

        let again = try store.update(back, kernel: new.kernel, version: KosmosVersion("0.12.205")!)
        let kept = try store.keepUpdate(again)
        XCTAssertFalse(kept.canGoBack)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.previousKernel.path))
        XCTAssertEqual(try store.load(kept.folder).record.version, KosmosVersion("0.12.205"))
    }

    /// A zip holding a list that names its version.
    func essentials(_ version: String) throws -> URL {
        let from = root.appendingPathComponent("from-\(version)")
        try FileManager.default.createDirectory(at: from, withIntermediateDirectories: true)
        try Data("apps \(version)".utf8).write(to: from.appendingPathComponent("index.txt"))
        let zip = root.appendingPathComponent("essentials-\(version).zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", from.path, zip.path]
        try p.run(); p.waitUntilExit()
        return zip
    }

    func testEssentialsFollowTheKernel() throws {
        func apps(_ folder: URL) -> String? { try? String(contentsOf: folder.appendingPathComponent("index.txt"), encoding: .utf8) }
        let old = try release("0.12.570")
        let new = try release("0.12.571")
        let newer = try release("0.12.572")
        var m = try store.create(settings: MachineSettings(name: "E"), version: KosmosVersion("0.12.570"),
                                 kernel: old.kernel, homeGz: old.home)
        XCTAssertNil(apps(m.essentials))

        m = try store.update(m, kernel: new.kernel, essentials: try essentials("571"), version: KosmosVersion("0.12.571")!)
        XCTAssertEqual(apps(m.essentials), "apps 571")
        m = try store.keepUpdate(m)
        m = try store.update(m, kernel: newer.kernel, essentials: try essentials("572"), version: KosmosVersion("0.12.572")!)
        XCTAssertEqual(apps(m.essentials), "apps 572")
        XCTAssertEqual(apps(m.previousEssentials), "apps 571")

        m = try store.goBack(m)
        XCTAssertEqual(apps(m.essentials), "apps 571")
        XCTAssertNil(apps(m.previousEssentials))

        // A damaged file changes nothing.
        let broken = root.appendingPathComponent("broken.zip")
        try Data("no zip".utf8).write(to: broken)
        XCTAssertThrowsError(try store.update(m, kernel: newer.kernel, essentials: broken,
                                              version: KosmosVersion("0.12.572")!))
        XCTAssertEqual(apps(m.essentials), "apps 571")
        XCTAssertEqual(try String(contentsOf: m.kernel, encoding: .utf8), "kernel 0.12.571")
    }

    func testEssentialsServer() async throws {
        let folder = root.appendingPathComponent("served")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let body = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try body.write(to: folder.appendingPathComponent("music.zip"))
        try Data("private".utf8).write(to: root.appendingPathComponent("secret"))
        let server = try EssentialsServer(folder: folder)
        defer { server.close() }

        func get(_ path: String, from: Int? = nil) async throws -> (Int, Data) {
            var r = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/\(path)")!)
            if let from { r.setValue("bytes=\(from)-", forHTTPHeaderField: "Range") }
            let (d, a) = try await URLSession(configuration: .ephemeral).data(for: r)
            return ((a as! HTTPURLResponse).statusCode, d)
        }

        let whole = try await get("music.zip")
        XCTAssertEqual(whole.0, 200); XCTAssertEqual(whole.1, body)
        let rest = try await get("music.zip", from: 699_990)
        XCTAssertEqual(rest.0, 206); XCTAssertEqual(rest.1, body.suffix(10))
        let past = try await get("music.zip", from: 700_000)
        XCTAssertEqual(past.0, 416)
        for outside in ["..%2Fsecret", "%2e%2e/secret", "nothing", ""] {
            let a = try await get(outside)
            XCTAssertEqual(a.0, 404, outside)
        }
    }

    func testAfterARunThatReachedTheDesktop() throws {
        let old = try release("0.12.180")
        let new = try release("0.12.185")
        var m = try store.create(settings: MachineSettings(name: "U"), version: KosmosVersion("0.12.180"),
                                 kernel: old.kernel, homeGz: old.home)
        m = try store.update(m, kernel: new.kernel, version: KosmosVersion("0.12.185")!)
        // A run that stopped before the desktop keeps the way back.
        m = try store.afterRun(m, log: "starting wm\nwm: the window server answers\n")
        XCTAssertTrue(m.canGoBack)
        m = try store.afterRun(m, log: "wm: the desktop drawn with: none - framebuffer\n")
        XCTAssertFalse(m.canGoBack)
        XCTAssertEqual(m.record.version, KosmosVersion("0.12.185"))
    }

    func testTrashIsNotForGood() throws {
        let r = try release("1.0.0")
        let m = try store.create(settings: MachineSettings(name: "Gone"), version: nil,
                                 kernel: r.kernel, homeGz: r.home)
        let where_ = try store.trash(m)
        XCTAssertTrue(store.machines().isEmpty)
        if let where_ {
            XCTAssertTrue(FileManager.default.fileExists(atPath: where_.path))
            try? FileManager.default.removeItem(at: where_)   // the test's own leftovers
        }
    }

    func testUpdateTakesTheMachinesOwnArchitecture() throws {
        let old = try release("0.12.208")
        var settings = MachineSettings(name: "Arm")
        settings.architecture = .aarch64
        let arm = try store.create(settings: settings, version: KosmosVersion("0.12.208")!,
                                   kernel: old.kernel, homeGz: old.home)
        let x86 = try store.create(settings: MachineSettings(name: "X86"), version: KosmosVersion("0.12.208")!,
                                   kernel: old.kernel, homeGz: old.home)
        XCTAssertEqual(try store.load(arm.folder).record.settings.architecture, .aarch64)

        let armKernel = root.appendingPathComponent("arm.elf")
        let x86Kernel = root.appendingPathComponent("x86.bin")
        try Data("arm 0.12.209".utf8).write(to: armKernel)
        try Data("x86 0.12.209".utf8).write(to: x86Kernel)
        func asset(_ n: String) -> ReleaseAsset {
            ReleaseAsset(name: n, size: 1, url: URL(string: "https://example.invalid/\(n)")!, digest: nil)
        }
        let both = Release(tag: "v0.12.209", version: KosmosVersion("0.12.209")!, title: "", notes: "",
                           published: nil,
                           assets: [asset("kosmos-0.12.209-aarch64.elf"), asset("kosmos-0.12.209-x86_64.bin"),
                                    asset("kosmos-0.12.209-home-aarch64.img.gz"), asset("kosmos-0.12.209-home.img.gz"),
                                    asset("SHA256SUMS")])
        let files = ["kosmos-0.12.209-aarch64.elf": armKernel, "kosmos-0.12.209-x86_64.bin": x86Kernel]
        XCTAssertEqual(both.updateFiles(for: [.aarch64, .x86_64, .aarch64]).map(\.name),
                       ["kosmos-0.12.209-x86_64.bin", "kosmos-0.12.209-aarch64.elf"])

        let a = try store.update(arm, from: both, files: files)
        XCTAssertEqual(try String(contentsOf: a.kernel, encoding: .utf8), "arm 0.12.209")
        let x = try store.update(x86, from: both, files: files)
        XCTAssertEqual(try String(contentsOf: x.kernel, encoding: .utf8), "x86 0.12.209")

        // A release built for x86-64 only has no update for an ARM machine,
        // and the machine is left as it was.
        let x86Only = Release(tag: "v0.12.210", version: KosmosVersion("0.12.210")!, title: "", notes: "",
                              published: nil, assets: [asset("kosmos-0.12.210-x86_64.bin"), asset("SHA256SUMS")])
        XCTAssertEqual(x86Only.updateFiles(for: [.aarch64]), [])
        XCTAssertThrowsError(try store.update(a, from: x86Only, files: ["kosmos-0.12.210-x86_64.bin": x86Kernel])) {
            XCTAssertEqual(($0 as? StoreError).map { "\($0.localizedDescription)" },
                           "Kosmos 0.12.210 has no ARM build, so there is no update for this machine.")
        }
        XCTAssertEqual(try String(contentsOf: a.kernel, encoding: .utf8), "arm 0.12.209")
        XCTAssertEqual(try store.load(a.folder).record.version, KosmosVersion("0.12.209"))
    }

}

final class RunLogTests: XCTestCase {
    func testDesktopReachedFromTheConsole() {
        // Lines from 0.12.185's console, started by the launcher.
        let up = "starting wm\nwm: the window server composes, 1920x1080\nwm: the desktop drawn with: none - framebuffer\n"
        XCTAssertTrue(MachineRun.reachedDesktop(up))
        XCTAssertFalse(MachineRun.reachedDesktop("starting wm\nwm: the window server answers\n"))
    }

    func testTail() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("kl-tail-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: u) }
        try (1...500).map { "line \($0)" }.joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8)
        XCTAssertEqual(MachineRun.tail(of: u, lines: 3), "line 498\nline 499\nline 500")
    }

}
