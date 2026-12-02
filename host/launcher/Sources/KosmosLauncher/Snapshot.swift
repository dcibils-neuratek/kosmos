// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// `--snapshot <folder>`: the window and each sheet drawn off the screen
// into PNGs, from the same views and the same model the application uses.
// It is how the window is looked at without a person, and without the
// screen-recording permission a screen capture would need.

import AppKit
import LauncherCore
import SwiftUI

@MainActor
enum Snapshot {
    static func run(into folder: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let model = LauncherModel()
        // The release check is a network call; wait for it a little.
        let deadline = Date().addingTimeInterval(8)
        while model.latest == nil && model.releaseError == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }

        func shot<V: View>(_ name: String, _ size: CGSize, _ view: V) {
            let host = NSHostingView(rootView: view.environmentObject(model))
            host.sizingOptions = [.minSize]   // as the Window scene's .contentMinSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: 40, y: 40))
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            // The application's own window, which needs no permission to
            // capture; drawn into a bitmap when the system will not give it.
            var image: NSBitmapImageRep?
            if let cg = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                                                [.boundsIgnoreFraming, .bestResolution]) {
                image = NSBitmapImageRep(cgImage: cg)
            } else if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                image = rep
            }
            let url = folder.appendingPathComponent("\(name).png")
            try? image?.representation(using: .png, properties: [:])?.write(to: url)
            print("\(name): \(url.path)")
            window.orderOut(nil)
        }

        shot("window", CGSize(width: 900, height: 640), ContentView())
        if let m = model.machines.first {
            shot("settings", CGSize(width: 620, height: 520), SettingsSheet(machine: m))
        }
        if let r = model.latest {
            shot("update", CGSize(width: 520, height: 520), UpdateSheet(release: r))
            if let k = r.kernel(for: model.newMachineArchitecture(r)) {
                model.transfer = Transfer(purpose: .update([]), release: r, files: [k.name],
                                          progress: FetchProgress(file: k.name, fileIndex: 1, fileCount: 2,
                                                                  current: DownloadProgress(received: 30_000_000,
                                                                                            total: k.size,
                                                                                            bytesPerSecond: 14e6),
                                                                  receivedAll: 30_000_000, totalAll: k.size))
                shot("downloading", CGSize(width: 520, height: 330), TransferSheet())
                model.transfer = nil
            }
        }
        let saved = model.qemu
        model.qemu = .missing(brew: nil)
        shot("no-qemu", CGSize(width: 900, height: 640), ContentView())
        model.qemu = saved
        shot("first-run", CGSize(width: 900, height: 640), FirstRunView())
    }
}
