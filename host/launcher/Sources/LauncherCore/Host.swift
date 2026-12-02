// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// What this computer is: its processor, memory and cores. The processor is
// what decides the accelerator, since HVF only speeds up a guest of the
// Mac's own kind: an AArch64 machine on Apple silicon, an x86-64 one on an
// Intel Mac. Anything else is emulated.

import Foundation

/// The processor a machine has. A release carries a kernel and a /Home for
/// each architecture it was built for; x86-64 since the first, AArch64 since
/// the release after 0.12.208, when Kosmos first booted under HVF.
public enum Architecture: String, Codable, CaseIterable, Sendable {
    case x86_64
    case aarch64

    /// The word a person reads.
    public var displayName: String {
        switch self {
        case .x86_64: return "x86-64"
        case .aarch64: return "ARM"
        }
    }
}

public struct HostInfo: Equatable, Sendable {
    public enum CPU: String, Sendable { case arm64, x86_64 }

    public var cpu: CPU
    public var memoryBytes: UInt64
    public var cores: Int

    public init(cpu: CPU, memoryBytes: UInt64, cores: Int) {
        self.cpu = cpu
        self.memoryBytes = memoryBytes
        self.cores = cores
    }

    /// This Mac. `hw.optional.arm64` rather than the binary's own
    /// architecture, so the answer is right under Rosetta too.
    public static var current: HostInfo {
        var arm: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let isArm = sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0 && arm == 1
        let info = ProcessInfo.processInfo
        return HostInfo(cpu: isArm ? .arm64 : .x86_64,
                        memoryBytes: info.physicalMemory,
                        cores: info.processorCount)
    }

    /// The architecture this Mac runs without emulating.
    public var native: Architecture { cpu == .arm64 ? .aarch64 : .x86_64 }

    /// True when a machine of this architecture has to be emulated here.
    public func emulates(_ arch: Architecture) -> Bool { arch != native }

    public var memoryGB: Int { Int(memoryBytes / (1 << 30)) }
}
