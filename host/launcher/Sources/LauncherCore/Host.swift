// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// What this computer is: its processor, memory and cores. The processor is
// what decides the accelerator, since HVF only speeds up a guest of the
// Mac's own kind and every release today is x86-64.

import Foundation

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

    /// True when a release (x86-64) has to be emulated here.
    public var emulatesRelease: Bool { cpu != .x86_64 }

    public var memoryGB: Int { Int(memoryBytes / (1 << 30)) }
}
