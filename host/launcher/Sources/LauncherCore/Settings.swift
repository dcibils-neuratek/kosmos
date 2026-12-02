// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// A machine's settings, as `machine.json` keeps them. The defaults are
// `run-kosmos-x86.sh`'s with no options, and a test holds them to it; an
// AArch64 machine's are `run-kosmos-arm.sh`'s.

import Foundation

public struct ScreenSize: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) { self.width = width; self.height = height }

    /// `1920x1080`, the form `opt/kosmos/fb` takes.
    public init?(_ text: String) {
        let p = text.lowercased().split(separator: "x")
        guard p.count == 2, let w = Int(p[0]), let h = Int(p[1]) else { return nil }
        self.init(width: w, height: h)
    }

    public var description: String { "\(width)x\(height)" }

    /// What `hal/fwcfg/fbpixels.c` takes.
    public static let smallest = ScreenSize(width: 640, height: 480)
    public static let largest = ScreenSize(width: 7680, height: 4320)

    public var isAllowed: Bool {
        width >= Self.smallest.width && height >= Self.smallest.height
            && width <= Self.largest.width && height <= Self.largest.height
    }

    public static let common: [ScreenSize] = [
        .init(width: 1280, height: 800), .init(width: 1440, height: 900),
        .init(width: 1920, height: 1080), .init(width: 2560, height: 1440),
        .init(width: 3840, height: 2160),
    ]
}

public struct MachineSettings: Codable, Equatable, Sendable {
    public enum Display: String, Codable, CaseIterable, Sendable {
        case ramfb          // what the release uses
        case virtioGPU      // a hardware pointer; not checked from a release
    }

    public enum StartAt: String, Codable, CaseIterable, Sendable {
        case desktop        // opt/kosmos/boot=wm
        case prompt         // nothing: the prompt
    }

    public enum Accelerator: String, Codable, CaseIterable, Sendable {
        case automatic      // HVF when the machine is this Mac's own kind
        case emulation      // TCG always
    }

    public var name: String
    /// Chosen when the machine is made and never changed after: the
    /// applications installed on its /Home were built for it. A machine.json
    /// from before there was a choice is x86-64, which is all there was.
    public var architecture: Architecture = .x86_64
    public var memoryGB: Int = 4
    public var processors: Int = 4
    /// nil leaves the size to Kosmos, as the script does without `-r`.
    public var screen: ScreenSize? = nil
    public var scaleToFit: Bool = false
    public var fullScreen: Bool = false
    /// false is `-serial` in the script: no window, the console only.
    public var window: Bool = true
    public var display: Display = .ramfb
    public var sound: Bool = true
    public var network: Bool = true
    /// Host port forwarded to Kosmos's VNC server (5900), or nil.
    public var vncPort: Int? = nil
    /// Host port forwarded to Kosmos's SSH server (22), or nil.
    public var sshPort: Int? = nil
    public var startAt: StartAt = .desktop
    public var accelerator: Accelerator = .automatic
    /// `opt/kosmos/release=1`: Sandboxes, Linux and Automations left out.
    public var release: Bool = true

    public init(name: String) { self.name = name }

    public init(from decoder: Decoder) throws {
        // Every field optional on the way in, so a machine.json written by
        // an older launcher still opens.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MachineSettings(name: try c.decode(String.self, forKey: .name))
        name = d.name
        architecture = try c.decodeIfPresent(Architecture.self, forKey: .architecture) ?? d.architecture
        memoryGB = try c.decodeIfPresent(Int.self, forKey: .memoryGB) ?? d.memoryGB
        processors = try c.decodeIfPresent(Int.self, forKey: .processors) ?? d.processors
        screen = try c.decodeIfPresent(ScreenSize.self, forKey: .screen)
        scaleToFit = try c.decodeIfPresent(Bool.self, forKey: .scaleToFit) ?? d.scaleToFit
        fullScreen = try c.decodeIfPresent(Bool.self, forKey: .fullScreen) ?? d.fullScreen
        window = try c.decodeIfPresent(Bool.self, forKey: .window) ?? d.window
        display = try c.decodeIfPresent(Display.self, forKey: .display) ?? d.display
        sound = try c.decodeIfPresent(Bool.self, forKey: .sound) ?? d.sound
        network = try c.decodeIfPresent(Bool.self, forKey: .network) ?? d.network
        vncPort = try c.decodeIfPresent(Int.self, forKey: .vncPort)
        sshPort = try c.decodeIfPresent(Int.self, forKey: .sshPort)
        startAt = try c.decodeIfPresent(StartAt.self, forKey: .startAt) ?? d.startAt
        accelerator = try c.decodeIfPresent(Accelerator.self, forKey: .accelerator) ?? d.accelerator
        release = try c.decodeIfPresent(Bool.self, forKey: .release) ?? d.release
    }

    /// What is wrong with these settings, in words for the window; empty
    /// when they can be started.
    public func problems(on host: HostInfo) -> [String] {
        var out: [String] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("The machine needs a name.") }
        if memoryGB < 1 { out.append("Kosmos needs at least 1 GB of memory.") }
        if processors < 1 { out.append("Kosmos needs at least one processor.") }
        if let s = screen, !s.isAllowed {
            out.append("The screen can be from 640 x 480 to 7680 x 4320.")
        }
        for (what, p) in [("VNC", vncPort), ("SSH", sshPort)] {
            if let p, !(1024...65535).contains(p) {
                out.append("The \(what) port has to be between 1024 and 65535.")
            }
        }
        if let a = vncPort, let b = sshPort, a == b { out.append("VNC and SSH need different ports.") }
        return out
    }

    /// Said beside the memory, not refused: QEMU will try.
    public func memoryWarning(on host: HostInfo) -> String? {
        memoryGB > host.memoryGB
            ? "This computer has \(host.memoryGB) GB; more than that will make it swap."
            : nil
    }
}
