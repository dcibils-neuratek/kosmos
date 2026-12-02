// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The home image arrives gzipped and is unpacked once per machine, by
// .NET's own GZipStream - there is no gzip on a Windows PC to call, as the
// Mac's /usr/bin/gzip is. What this adds is writing the result sparse: a
// run of zeros is skipped rather than written, so a disk with a gigabyte of
// empty room in it does not take a gigabyte here.
//
// On NTFS a skipped run is only a hole when the file is marked sparse
// first (FSCTL_SET_SPARSE); without the mark Windows fills the gap with
// zeros on the disk, which is correct and merely larger. `Sparse` says
// which it was. On a Mac (the tests) APFS makes the holes by itself.

using System.IO.Compression;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Kosmos.Launcher;

public static class Unpack
{
    /// The size gzip's trailer records: the unpacked length modulo 2^32,
    /// which is exact for anything under 4 GB and a fair guess above.
    public static long? GzipSize(string path)
    {
        try
        {
            using var f = File.OpenRead(path);
            if (f.Length < 4) return null;
            f.Seek(-4, SeekOrigin.End);
            var b = new byte[4];
            f.ReadExactly(b);
            return BitConverter.ToUInt32(b, 0);
        }
        catch (IOException) { return null; }
    }

    /// Unpacks `source` to `destination`; true when the file was made
    /// sparse.
    public static bool Gunzip(string source, string destination, Action<double>? progress = null)
    {
        var part = destination + ".part";
        if (File.Exists(part)) File.Delete(part);
        var expected = GzipSize(source) ?? 0;
        var sparse = false;
        try
        {
            using (var input = File.OpenRead(source))
            using (var gz = new GZipStream(input, CompressionMode.Decompress))
            using (var output = new FileStream(part, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None, 1 << 20))
            {
                sparse = MarkSparse(output.SafeFileHandle);
                var buffer = new byte[1 << 20];
                long written = 0;
                var lastReported = -1;
                while (true)
                {
                    var n = gz.ReadAtLeast(buffer, buffer.Length, throwOnEndOfStream: false);
                    if (n == 0) break;
                    var chunk = buffer.AsSpan(0, n);
                    if (chunk.IndexOfAnyExcept((byte)0) < 0)
                    {
                        output.Position = written + n;
                    }
                    else
                    {
                        output.Position = written;
                        output.Write(chunk);
                    }
                    written += n;
                    if (expected > 0 && progress is not null)
                    {
                        var pct = (int)(written * 100 / expected);
                        if (pct != lastReported) { lastReported = pct; progress(Math.Min(1, pct / 100.0)); }
                    }
                }
                // A file that ends in zeros has to be as long as it says.
                output.SetLength(written);
            }
            File.Move(part, destination, overwrite: true);
            return sparse;
        }
        catch (Exception e) when (e is InvalidDataException or IOException)
        {
            try { File.Delete(part); } catch { }
            throw new UnpackException(e.Message);
        }
    }

    const uint FsctlSetSparse = 0x000900C4;

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle device, uint code, IntPtr inBuffer, uint inSize,
                                       IntPtr outBuffer, uint outSize, out uint returned, IntPtr overlapped);

    /// Marks a file sparse on NTFS; false anywhere that cannot.
    public static bool MarkSparse(SafeFileHandle handle)
    {
        if (!OperatingSystem.IsWindows()) return false;
        try { return DeviceIoControl(handle, FsctlSetSparse, IntPtr.Zero, 0, IntPtr.Zero, 0, out _, IntPtr.Zero); }
        catch { return false; }
    }

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern uint GetCompressedFileSizeW(string path, out uint high);

    /// The bytes a file takes on the disk here - less than its length when
    /// it is sparse. Windows only; null elsewhere.
    public static long? AllocatedBytes(string path)
    {
        if (!OperatingSystem.IsWindows() || !File.Exists(path)) return null;
        var low = GetCompressedFileSizeW(path, out var high);
        if (low == 0xFFFFFFFF && Marshal.GetLastWin32Error() != 0) return null;
        return ((long)high << 32) | low;
    }
}

public sealed class UnpackException(string why) : Exception($"The home image could not be unpacked: {why}");
