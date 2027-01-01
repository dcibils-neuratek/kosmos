// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The home image arrives gzipped and is unpacked once per machine. The
// system's own gzip does the inflating; what this adds is writing the
// result sparse - a run of zeros is skipped rather than written - so a
// disk with a gigabyte of empty room in it does not take a gigabyte here.

import Foundation

public enum Unpack {
    /// The size gzip's trailer records: the unpacked length modulo 2^32,
    /// which is exact for anything under 4 GB and a fair guess above.
    public static func gzipSize(_ url: URL) -> Int64? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let end = try? h.seekToEnd(), end >= 4 else { return nil }
        try? h.seek(toOffset: end - 4)
        guard let d = try? h.read(upToCount: 4), d.count == 4 else { return nil }
        return Int64(d[0]) | Int64(d[1]) << 8 | Int64(d[2]) << 16 | Int64(d[3]) << 24
    }

    /// A zip's files into a new folder.
    public static func unzip(_ source: URL, to folder: URL) throws {
        let p = Process()
        let errors = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", source.path, folder.path]
        p.standardError = errors
        try p.run()
        let said = errors.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: folder)
            throw UnpackError.failed(String(decoding: said.prefix(300), as: UTF8.self))
        }
    }

    public static func gunzip(_ source: URL, to destination: URL,
                              progress: ((Double) -> Void)? = nil) throws {
        let fm = FileManager.default
        let part = destination.appendingPathExtension("part")
        try? fm.removeItem(at: part)
        fm.createFile(atPath: part.path, contents: nil)
        let out = try FileHandle(forWritingTo: part)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-dc", source.path]
        let pipe = Pipe()
        let errors = Pipe()
        p.standardOutput = pipe
        p.standardError = errors
        try p.run()

        let expected = gzipSize(source) ?? 0
        var written: Int64 = 0
        var lastReported = -1
        let reader = pipe.fileHandleForReading
        do {
            while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
                if chunk.allSatisfy({ $0 == 0 }) {
                    try out.seek(toOffset: UInt64(written + Int64(chunk.count)))
                } else {
                    try out.seek(toOffset: UInt64(written))
                    try out.write(contentsOf: chunk)
                }
                written += Int64(chunk.count)
                if expected > 0, let progress {
                    let pct = Int(Double(written) * 100 / Double(expected))
                    if pct != lastReported { lastReported = pct; progress(min(1, Double(pct) / 100)) }
                }
            }
            // A file that ends in zeros has to be as long as it says.
            try out.truncate(atOffset: UInt64(written))
            try out.close()
        } catch {
            p.terminate()
            try? out.close()
            try? fm.removeItem(at: part)
            throw error
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            try? fm.removeItem(at: part)
            let why = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw UnpackError.failed(why.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: part, to: destination)
    }
}

public enum UnpackError: Error, LocalizedError {
    case failed(String)
    public var errorDescription: String? {
        if case .failed(let why) = self { return "The launcher could not open the download: \(why)" }
        return nil
    }
}
