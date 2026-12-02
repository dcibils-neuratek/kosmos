// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// What this computer is: its processor, memory and cores, and whether
// Windows Hypervisor Platform is there for QEMU's WHPX. Every release is
// x86-64, so a PC with an x86-64 processor and the feature turned on can
// run it accelerated; anything else runs it under QEMU's emulator (TCG).
//
// The check asks the platform itself: WinHvPlatform.dll exists only when
// the feature is turned on, and its WHvGetCapability says whether a
// hypervisor is running. Nothing here turns the feature on - that needs an
// administrator and a restart, and the window says how.

using System.Runtime.InteropServices;

namespace Kosmos.Launcher;

public enum HypervisorPlatform
{
    /// WHvGetCapability answered that a hypervisor is present.
    Available,
    /// WinHvPlatform.dll is not there: the feature is turned off.
    TurnedOff,
    /// The feature is on and no hypervisor is running (it waits for a
    /// restart, or the processor's virtualisation is off in the firmware).
    NotRunning,
    /// Not Windows, or not an x86-64 processor.
    NotHere,
}

public sealed record HostInfo(Architecture Cpu, ulong MemoryBytes, int Cores, HypervisorPlatform Hypervisor)
{
    /// This PC.
    public static HostInfo Current => new(RuntimeInformation.OSArchitecture,
                                          (ulong)GC.GetGCMemoryInfo().TotalAvailableMemoryBytes,
                                          Environment.ProcessorCount, Whpx.Probe());

    /// True when a release (x86-64) cannot be accelerated here.
    public bool EmulatesRelease => Cpu != Architecture.X64 || Hypervisor != HypervisorPlatform.Available;

    /// The processor is not an x86-64, so no accelerator could help.
    public bool ForeignProcessor => Cpu != Architecture.X64;

    public int MemoryGB => (int)(MemoryBytes / (1UL << 30));
}

public static class Whpx
{
    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    delegate int WHvGetCapability(int code, out int buffer, uint size, out uint written);

    const int HypervisorPresent = 0;   // WHvCapabilityCodeHypervisorPresent

    public static HypervisorPlatform Probe()
    {
        if (!OperatingSystem.IsWindows() || RuntimeInformation.OSArchitecture != Architecture.X64)
            return HypervisorPlatform.NotHere;
        if (!NativeLibrary.TryLoad("WinHvPlatform.dll", typeof(Whpx).Assembly,
                                   DllImportSearchPath.System32, out var lib))
            return HypervisorPlatform.TurnedOff;
        try
        {
            if (!NativeLibrary.TryGetExport(lib, "WHvGetCapability", out var fn)) return HypervisorPlatform.TurnedOff;
            var call = Marshal.GetDelegateForFunctionPointer<WHvGetCapability>(fn);
            var hr = call(HypervisorPresent, out var present, 4, out _);
            return hr >= 0 && present != 0 ? HypervisorPlatform.Available : HypervisorPlatform.NotRunning;
        }
        catch
        {
            return HypervisorPlatform.NotRunning;
        }
        finally
        {
            NativeLibrary.Free(lib);
        }
    }

    /// How to turn it on, for the window.
    public const string HowToTurnOn =
        "Open Start, type \"Turn Windows features on or off\", tick Windows Hypervisor Platform, "
        + "choose OK, and restart the computer.";
}
