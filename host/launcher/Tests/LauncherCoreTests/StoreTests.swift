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
