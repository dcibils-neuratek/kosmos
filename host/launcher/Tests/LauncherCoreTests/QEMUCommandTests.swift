// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// H1's check: the launcher's command line against `run-kosmos-x86.sh`'s.
// The script itself is run, beside a kernel and a disk named as a release
// names them, with a `qemu-system-x86_64` first on PATH that only writes
// down the arguments it was given. The two lists have to be the same, for
// the defaults and for each of the script's options.

import LauncherCore
import XCTest

final class QEMUCommandTests: XCTestCase {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let script = repo.appendingPathComponent("run-kosmos-x86.sh")
    let appleSilicon = HostInfo(cpu: .arm64, memoryBytes: 16 << 30, cores: 10)
    let intel = HostInfo(cpu: .x86_64, memoryBytes: 16 << 30, cores: 8)

    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kl-cmd-\(UUID().uuidString)", isDirectory: true)
        let bin = dir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data().write(to: dir.appendingPathComponent("kosmos-0.12.185-x86_64.bin"))
        try Data().write(to: dir.appendingPathComponent("kosmos-0.12.185-home.img"))
        let fake = bin.appendingPathComponent("qemu-system-x86_64")
        try "#!/bin/sh\nprintf '%s\\0' \"$@\" > \"$ARGS_OUT\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        try FileManager.default.copyItem(at: Self.script, to: dir.appendingPathComponent("run-kosmos-x86.sh"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// What the script hands QEMU for these options.
    func scriptArguments(_ options: [String]) throws -> [String] {
        let out = dir.appendingPathComponent("args")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Called as the release does: `sh run-kosmos-x86.sh`, from its folder.
        p.arguments = ["./run-kosmos-x86.sh"] + options
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = dir.appendingPathComponent("bin").path + ":/usr/bin:/bin"
        env["ARGS_OUT"] = out.path
        p.environment = env
        p.standardOutput = Pipe()
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let data = try Data(contentsOf: out)
        return data.split(separator: 0, omittingEmptySubsequences: false).dropLast()
            .map { String(decoding: $0, as: UTF8.self) }
    }

    func launcherArguments(_ s: MachineSettings, host: HostInfo? = nil) -> [String] {
        QEMUCommand.make(settings: s, kernel: "./kosmos-0.12.185-x86_64.bin",
                         home: "./kosmos-0.12.185-home.img", host: host ?? appleSilicon,
                         console: .stdio).arguments
    }

    func testScriptIsThere() {
        XCTAssertTrue(FileManager.default.fileExists(atPath: Self.script.path), Self.script.path)
    }

    func testDefaultsAreTheScripts() throws {
        XCTAssertEqual(launcherArguments(MachineSettings(name: "Everyday")), try scriptArguments([]))
    }

    func testScreenSize() throws {
        var s = MachineSettings(name: "Big")
        s.screen = ScreenSize(width: 2560, height: 1440)
        XCTAssertEqual(launcherArguments(s), try scriptArguments(["-r", "2560x1440"]))
    }

    func testMemory() throws {
        var s = MachineSettings(name: "M")
        s.memoryGB = 8
        XCTAssertEqual(launcherArguments(s), try scriptArguments(["-m", "8G"]))
    }

    func testNoSound() throws {
        var s = MachineSettings(name: "Quiet")
        s.sound = false
        XCTAssertEqual(launcherArguments(s), try scriptArguments(["-nosound"]))
    }

    func testPrompt() throws {
        var s = MachineSettings(name: "Prompt")
        s.startAt = .prompt
        XCTAssertEqual(launcherArguments(s), try scriptArguments(["-shell"]))
    }

    func testSerialOnly() throws {
        // `-serial` is no window, and the prompt rather than the desktop.
        var s = MachineSettings(name: "Console")
        s.window = false
        s.startAt = .prompt
        XCTAssertEqual(launcherArguments(s), try scriptArguments(["-serial"]))
    }

    func testEverythingAtOnce() throws {
        var s = MachineSettings(name: "All")
        s.memoryGB = 6
        s.screen = ScreenSize(width: 1280, height: 800)
        s.sound = false
        s.startAt = .prompt
        XCTAssertEqual(launcherArguments(s), try scriptArguments(["-r", "1280x800", "-m", "6G", "-nosound", "-shell"]))
    }

    // What the launcher adds, and that it changes nothing else.

    func testLauncherConsole() {
        let s = MachineSettings(name: "Everyday")
        let a = QEMUCommand.make(settings: s, kernel: "/m/kernel.bin", home: "/m/home.img", host: appleSilicon,
                                 console: .launcher(serialLog: "/l/run.log", qmpSocket: "/tmp/k.qmp",
                                                    title: "Kosmos - Everyday")).arguments
        var expected = QEMUCommand.make(settings: s, kernel: "/m/kernel.bin", home: "/m/home.img",
                                        host: appleSilicon, console: .stdio).arguments
        let i = expected.firstIndex(of: "mon:stdio")! - 1
        expected.replaceSubrange(i...(i + 1), with: [
            "-chardev", "file,id=s0,path=/l/run.log,append=on", "-serial", "chardev:s0",
            "-qmp", "unix:/tmp/k.qmp,server=on,wait=off"])
        expected.insert(contentsOf: ["-name", "Kosmos - Everyday"], at: expected.count - 2)
        XCTAssertEqual(a, expected)
    }

    func testIntelMacGetsHVF() {
        let a = launcherArguments(MachineSettings(name: "I"), host: intel)
        XCTAssertTrue(a.joined(separator: " ").contains("-accel hvf -cpu host"))
        var s = MachineSettings(name: "I")
        s.accelerator = .emulation
        XCTAssertFalse(launcherArguments(s, host: intel).contains("hvf"))
        XCTAssertFalse(launcherArguments(MachineSettings(name: "A")).contains("hvf"))
    }

    func testNetworkOffAndForwards() {
        var s = MachineSettings(name: "N")
        s.network = false
        let off = launcherArguments(s)
        XCTAssertTrue(off.joined(separator: " ").contains("-nic none"))
        XCTAssertFalse(off.contains("virtio-net-pci,netdev=n0"))
        s.network = true
        s.vncPort = 5901
        s.sshPort = 2222
        XCTAssertTrue(launcherArguments(s).contains(
            "user,id=n0,hostfwd=tcp:127.0.0.1:5901-:5900,hostfwd=tcp:127.0.0.1:2222-:22"))
    }

    func testDisplayChoices() {
        var s = MachineSettings(name: "D")
        s.display = .virtioGPU
        s.scaleToFit = true
        s.fullScreen = true
        let a = launcherArguments(s)
        XCTAssertTrue(a.contains("virtio-gpu-pci"))
        XCTAssertFalse(a.contains("ramfb"))
        XCTAssertTrue(a.contains("cocoa,zoom-to-fit=on,full-screen=on"))
    }

    func testCommaInAPathIsDoubled() {
        let a = QEMUCommand.make(settings: MachineSettings(name: "C"), kernel: "/a,b/kernel.bin",
                                 home: "/a,b/home.img", host: appleSilicon, console: .stdio).arguments
        XCTAssertTrue(a.contains("file=/a,,b/home.img,format=raw,if=none,id=d0"))
        XCTAssertEqual(a.last, "/a,b/kernel.bin")
    }

    func testShellLine() {
        XCTAssertEqual(QEMUCommand.shellQuote("plain-1.2"), "plain-1.2")
        XCTAssertEqual(QEMUCommand.shellQuote("Application Support"), "'Application Support'")
        XCTAssertEqual(QEMUCommand.shellQuote("it's"), "'it'\\''s'")
    }

    func testSettingsProblems() {
        var s = MachineSettings(name: " ")
        s.screen = ScreenSize(width: 100, height: 100)
        s.vncPort = 80
        XCTAssertEqual(s.problems(on: appleSilicon).count, 3)
        s = MachineSettings(name: "Fine")
        XCTAssertEqual(s.problems(on: appleSilicon), [])
        s.memoryGB = 32
        XCTAssertNotNil(s.memoryWarning(on: appleSilicon))
    }

    func testOldMachineJsonStillOpens() throws {
        let old = #"{"name":"Old","memoryGB":2}"#
        let s = try JSONDecoder().decode(MachineSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.memoryGB, 2)
        XCTAssertEqual(s.processors, 4)
        XCTAssertTrue(s.sound)
    }

    func testOldMachineJsonIsX86() throws {
        let old = #"{"name":"Old"}"#
        let s = try JSONDecoder().decode(MachineSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.architecture, .x86_64)
        XCTAssertEqual(MachineSettings(name: "New").architecture, .x86_64)
        var arm = MachineSettings(name: "Arm")
        arm.architecture = .aarch64
        let data = try JSONEncoder().encode(arm)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""architecture":"aarch64""#))
        XCTAssertEqual(try JSONDecoder().decode(MachineSettings.self, from: data).architecture, .aarch64)
    }

    // An AArch64 machine: `run-kosmos-arm.sh`'s command, on virt.

    func armSettings(_ name: String = "Arm") -> MachineSettings {
        var s = MachineSettings(name: name)
        s.architecture = .aarch64
        return s
    }

    func armArguments(_ s: MachineSettings, host: HostInfo? = nil) -> [String] {
        QEMUCommand.make(settings: s, kernel: "./kosmos-0.12.209-aarch64.elf",
                         home: "./kosmos-0.12.209-home-aarch64.img", host: host ?? appleSilicon,
                         console: .stdio).arguments
    }

    static let armHead = ["-M", "virt,gic-version=3"]
    static let armBody = ["-m", "4G", "-smp", "4", "-no-reboot",
                          "-global", "virtio-mmio.force-legacy=false",
                          "-device", "virtio-keyboard-device", "-device", "virtio-tablet-device",
                          "-device", "virtio-rng-device",
                          "-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0",
                          "-drive", "file=./kosmos-0.12.209-home-aarch64.img,format=raw,if=none,id=d0",
                          "-device", "virtio-blk-device,drive=d0",
                          "-device", "ramfb", "-display", "cocoa", "-serial", "mon:stdio",
                          "-audiodev", "coreaudio,id=a0",
                          "-device", "virtio-sound-device,audiodev=a0,streams=1",
                          "-fw_cfg", "name=opt/kosmos/boot,string=wm",
                          "-fw_cfg", "name=opt/kosmos/release,string=1",
                          "-kernel", "./kosmos-0.12.209-aarch64.elf"]

    func testARMOnAppleSiliconIsHVF() {
        let c = QEMUCommand.make(settings: armSettings(), kernel: "./kosmos-0.12.209-aarch64.elf",
                                 home: "./kosmos-0.12.209-home-aarch64.img", host: appleSilicon, console: .stdio)
        XCTAssertEqual(c.executable, "qemu-system-aarch64")
        XCTAssertEqual(c.arguments, Self.armHead + ["-accel", "hvf", "-cpu", "host"] + Self.armBody)
    }

    func testARMEmulatedIsCortexA72() {
        let emulated = Self.armHead + ["-cpu", "cortex-a72"] + Self.armBody
        XCTAssertEqual(armArguments(armSettings(), host: intel), emulated)
        var s = armSettings()
        s.accelerator = .emulation
        XCTAssertEqual(armArguments(s, host: appleSilicon), emulated)
    }

    func testX86StaysAsItWasOnBothMacs() {
        // The architecture's default changes nothing for an x86-64 machine.
        let c = QEMUCommand.make(settings: MachineSettings(name: "X"), kernel: "k", home: "h",
                                 host: appleSilicon, console: .stdio)
        XCTAssertEqual(c.executable, "qemu-system-x86_64")
        XCTAssertEqual(Array(c.arguments.prefix(2)), ["-M", "q35"])
        XCTAssertFalse(c.arguments.contains("virtio-sound-device,audiodev=a0,streams=1"))
    }

    func testARMSoundHasOneStream() {
        let a = armArguments(armSettings())
        XCTAssertTrue(a.contains("virtio-sound-device,audiodev=a0,streams=1"))
        XCTAssertFalse(a.contains { $0.hasPrefix("virtio-sound-device") && !$0.hasSuffix("streams=1") })
        var s = armSettings()
        s.sound = false
        XCTAssertFalse(armArguments(s).contains { $0.contains("audiodev") })
        s.sound = true
        s.window = false
        XCTAssertFalse(armArguments(s).contains { $0.contains("audiodev") })
    }

    func testARMDevicesAndNetwork() {
        var s = armSettings()
        s.display = .virtioGPU
        s.network = false
        let a = armArguments(s)
        XCTAssertTrue(a.contains("virtio-gpu-device"))
        XCTAssertFalse(a.contains("ramfb"))
        XCTAssertTrue(a.joined(separator: " ").contains("-nic none"))
        XCTAssertFalse(a.contains("virtio-net-device,netdev=n0"))
        s.network = true
        s.vncPort = 5901
        s.sshPort = 2222
        XCTAssertTrue(armArguments(s).contains(
            "user,id=n0,hostfwd=tcp:127.0.0.1:5901-:5900,hostfwd=tcp:127.0.0.1:2222-:22"))
        XCTAssertFalse(armArguments(s).contains { $0.contains("pci") })
    }

    func testARMLauncherConsole() {
        let a = QEMUCommand.make(settings: armSettings(), kernel: "/m/kernel.bin", home: "/m/home.img",
                                 host: appleSilicon,
                                 console: .launcher(serialLog: "/l/run.log", qmpSocket: "/tmp/k.qmp",
                                                    title: "Kosmos - Arm")).arguments
        XCTAssertTrue(a.joined(separator: " ").contains(
            "-serial chardev:s0 -qmp unix:/tmp/k.qmp,server=on,wait=off"))
        XCTAssertEqual(Array(a.suffix(4)), ["-name", "Kosmos - Arm", "-kernel", "/m/kernel.bin"])
    }

    /// `run-kosmos-arm.sh` itself, as the x86-64 script is run above, when
    /// it is in the tree.
    func armScriptArguments(_ options: [String]) throws -> [String] {
        let script = Self.repo.appendingPathComponent("run-kosmos-arm.sh")
        guard FileManager.default.fileExists(atPath: script.path) else {
            throw XCTSkip("run-kosmos-arm.sh is not in the tree")
        }
        try Data().write(to: dir.appendingPathComponent("kosmos-0.12.209-aarch64.elf"))
        try Data().write(to: dir.appendingPathComponent("kosmos-0.12.209-home-aarch64.img"))
        let fake = dir.appendingPathComponent("bin/qemu-system-aarch64")
        if !FileManager.default.fileExists(atPath: fake.path) {
            try FileManager.default.copyItem(at: dir.appendingPathComponent("bin/qemu-system-x86_64"), to: fake)
            try FileManager.default.copyItem(at: script, to: dir.appendingPathComponent("run-kosmos-arm.sh"))
        }
        let out = dir.appendingPathComponent("args")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["./run-kosmos-arm.sh"] + options
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = dir.appendingPathComponent("bin").path + ":/usr/bin:/bin"
        env["ARGS_OUT"] = out.path
        p.environment = env
        p.standardOutput = Pipe()
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return try Data(contentsOf: out).split(separator: 0, omittingEmptySubsequences: false).dropLast()
            .map { String(decoding: $0, as: UTF8.self) }
    }

    func testARMDefaultsAreTheScripts() throws {
        XCTAssertEqual(armArguments(armSettings()), try armScriptArguments([]))
    }

    func testARMOptionsAreTheScripts() throws {
        var s = armSettings()
        s.memoryGB = 8
        s.screen = ScreenSize(width: 2560, height: 1440)
        s.sound = false
        s.startAt = .prompt
        XCTAssertEqual(armArguments(s), try armScriptArguments(["-r", "2560x1440", "-m", "8G", "-nosound", "-shell"]))
        var serial = armSettings()
        serial.window = false
        serial.startAt = .prompt
        XCTAssertEqual(armArguments(serial), try armScriptArguments(["-serial"]))
        var emulated = armSettings()
        emulated.accelerator = .emulation
        XCTAssertEqual(armArguments(emulated), try armScriptArguments(["-emulate"]))
    }

}
