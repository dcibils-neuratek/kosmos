// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The machine list and the chosen machine.

import AppKit
import LauncherCore
import SwiftUI

func sizeText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// The picture QEMU last took of a machine's screen, or its mark.
struct ScreenPicture: View {
    @EnvironmentObject var model: LauncherModel
    var machine: Machine
    var width: CGFloat
    var corner: CGFloat = 6

    var body: some View {
        let _ = model.pictureStamp
        if let image = NSImage(contentsOf: machine.screen) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: width, height: width * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: corner))
                .overlay(RoundedRectangle(cornerRadius: corner).stroke(.black.opacity(0.15)))
        } else {
            RoundedRectangle(cornerRadius: corner)
                .fill(LinearGradient(colors: [Color(red: 0.24, green: 0.36, blue: 0.84),
                                              Color(red: 0.11, green: 0.17, blue: 0.42)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: width, height: width * 9 / 16)
                .overlay(Text("K").font(.system(size: width * 0.22, weight: .semibold)).foregroundStyle(.white))
        }
    }
}

struct MachineList: View {
    @EnvironmentObject var model: LauncherModel
    @State private var renaming: Machine?
    @State private var newName = ""
    @State private var trashing: Machine?

    var body: some View {
        List(selection: $model.selection) {
            Section("Machines") {
                ForEach(model.machines) { m in
                    HStack(spacing: 9) {
                        ScreenPicture(machine: m, width: 48, corner: 4)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.name).fontWeight(.semibold).lineLimit(1)
                            Text("\(m.record.version?.description ?? "?") · \(model.isRunning(m) ? "running" : "stopped")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Circle().fill(model.isRunning(m) ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                    }
                    .padding(.vertical, 2)
                    .tag(m.id)
                    .contextMenu {
                        Button(model.isRunning(m) ? "Stop" : "Start") {
                            model.isRunning(m) ? model.stop(m) : model.start(m)
                        }
                        .disabled(!model.isRunning(m) && model.qemuPath == nil)
                        Button("Settings…") { model.editing = m }
                        Divider()
                        Button("Rename…") { newName = m.name; renaming = m }.disabled(model.isRunning(m))
                        Button("Duplicate") { model.duplicate(m) }.disabled(model.isRunning(m))
                        Button("Show in Finder") { model.showInFinder(m) }
                        Divider()
                        Button("Move to Trash…") { trashing = m }.disabled(model.isRunning(m))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .alert("Rename the machine", isPresented: Binding(get: { renaming != nil },
                                                          set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") {
                if let m = renaming, !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                    var s = m.record.settings
                    s.name = newName.trimmingCharacters(in: .whitespaces)
                    model.saveSettings(m, s)
                }
                renaming = nil
            }
        }
        .alert("Move \u{201C}\(trashing?.name ?? "")\u{201D} to the Trash?",
               isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } })) {
            Button("Cancel", role: .cancel) { trashing = nil }
            Button("Move to Trash", role: .destructive) {
                if let m = trashing { model.trash(m) }
                trashing = nil
            }
        } message: {
            Text("Its disk and everything on it go with it. You can take it back out of the Trash.")
        }
    }
}

struct DetailView: View {
    @EnvironmentObject var model: LauncherModel

    var qemuFound: Bool { if case .found = model.qemu { return true } else { return false } }

    var body: some View {
        VStack(spacing: 0) {
            if !qemuFound {
                if model.selected == nil {
                    QEMUStatus().padding([.horizontal, .top], 20)
                } else {
                    HStack {
                        Image(systemName: "exclamationmark.triangle")
                        Text(qemuLine)
                        Spacer()
                        Button("How to Install It") { model.showQEMUHelp = true }
                        Button("Check Again") { model.findQEMU() }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.4)))
                    .padding([.horizontal, .top], 20)
                }
            }
            machine
        }
    }

    var qemuLine: String {
        if case .tooOld(let q) = model.qemu {
            return "QEMU \(q.version.description) is too old to start Kosmos."
        }
        return "QEMU is not installed, so Kosmos cannot start."
    }

    @ViewBuilder var machine: some View {
        if let m = model.selected {
            MachineView(machine: m)
        } else {
            VStack(spacing: 14) {
                KosmosIcon(size: 56)
                Text("No machines yet").font(.title2.weight(.semibold))
                if let r = model.latest {
                    Text("Make one from Kosmos \(r.version.description), a download of "
                         + "\(sizeText(r.newMachineBytes(for: model.newMachineArchitecture(r)))).")
                        .foregroundStyle(.secondary)
                } else if let e = model.releaseError {
                    Text(e).foregroundStyle(.secondary)
                }
                Button("New Machine…") { model.showNewMachine = true }.keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct MachineView: View {
    @EnvironmentObject var model: LauncherModel
    var machine: Machine

    var settings: MachineSettings { machine.record.settings }

    var status: String {
        let v = "Kosmos \(machine.record.version?.description ?? "?")"
        switch model.state(of: machine) {
        case .starting?: return "\(v) · starting"
        case .stopping?: return "\(v) · stopping"
        case .running?:
            if let at = model.run(of: machine)?.startedAt {
                let minutes = Int(Date().timeIntervalSince(at) / 60)
                return "\(v) · running for " + (minutes < 1 ? "less than a minute"
                                                  : minutes == 1 ? "1 minute" : "\(minutes) minutes")
            }
            return "\(v) · running"
        default:
            return "\(v) · stopped"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let r = model.updateNotice {
                HStack {
                    Image(systemName: "arrow.down.circle")
                    Text("Kosmos \(r.version.description) is out.").fontWeight(.semibold)
                    Text(sizeText(model.updateBytes(r))).foregroundStyle(.secondary)
                    Spacer()
                    Button("See What's New") { model.showUpdate = true }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.35)))
            }

            HStack(alignment: .center, spacing: 14) {
                ScreenPicture(machine: machine, width: 128, corner: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(machine.name).font(.title3.weight(.semibold))
                    Text(status).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Settings") { model.editing = machine }
                switch model.state(of: machine) {
                case .starting?, .running?:
                    Button("Stop") { model.stop(machine) }.keyboardShortcut(".", modifiers: .command)
                case .stopping?:
                    Button("Force Quit") { model.forceQuit(machine) }
                default:
                    Button("Start") { model.start(machine) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.qemuPath == nil)
                }
            }

            if let r = model.latest, model.notCarried.contains(where: { $0.id == machine.id }) {
                HStack {
                    Image(systemName: "info.circle")
                    Text("Kosmos \(r.version.description) is out without an \(settings.architecture.displayName) build, "
                         + "so there is no update for this machine.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout).foregroundStyle(.secondary)
            }

            if machine.canGoBack, let prev = machine.record.previousVersion {
                HStack {
                    Image(systemName: "clock.arrow.circlepath")
                    Text("Updated from \(prev.description). The old version is kept until this one has reached the desktop once.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Go Back to \(prev.description)") { model.goBack(machine) }
                        .disabled(model.isRunning(machine))
                }
                .font(.callout)
            }

            VStack(spacing: 0) {
                row("Processor", settings.architecture.displayName)
                row("Memory", "\(settings.memoryGB) GB")
                row("Processors", "\(settings.processors)")
                row("Screen", screenText)
                row("Disk", diskText)
                row("Runs on", runsOnText, last: true)
            }
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))

            LogPane(text: model.logText.isEmpty
                        ? "Nothing yet: the console appears here once the machine starts."
                        : model.logText)
                .frame(minHeight: 90, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 6) {
                Text("Log").foregroundStyle(.secondary)
                Text("·").foregroundStyle(.secondary)
                Button("Open the log folder") { model.openLogFolder(machine) }.buttonStyle(.link)
                Text("·").foregroundStyle(.secondary)
                Button("Copy the command line") { model.copyCommandLine(machine) }.buttonStyle(.link)
            }
            .font(.callout)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    var screenText: String {
        let size = settings.screen.map { "\($0.width) × \($0.height)" } ?? "Kosmos's own size"
        if !settings.window { return "No window: the console only" }
        return size + (settings.fullScreen ? ", full screen" : ", in a window")
    }

    var diskText: String {
        var t = "/Home"
        if let size = machine.diskBytes { t += ", \(sizeText(size))" }
        if let here = machine.diskBytesUsedHere { t += ", \(sizeText(here)) on this Mac" }
        return t
    }

    var runsOnText: String {
        let arch = settings.architecture
        if model.host.emulates(arch) {
            return "Emulation (this Mac's processor is not an \(arch.displayName))"
        }
        if settings.accelerator == .emulation { return "Emulation (chosen in the settings)" }
        return "Hardware acceleration (HVF)"
    }

    func row(_ k: String, _ v: String, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(k).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                Text(v)
                Spacer()
            }
            .padding(.vertical, 8)
            if !last { Divider() }
        }
    }
}

/// The serial console: an AppKit text view, which keeps its own size out
/// of the layout and follows the end of the log unless it was scrolled up.
struct LogPane: NSViewRepresentable {
    var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(red: 0.086, green: 0.094, blue: 0.114, alpha: 1)
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        if let tv = scroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            tv.textColor = NSColor(white: 0.85, alpha: 1)
            tv.textContainerInset = NSSize(width: 8, height: 8)
        }
        return scroll
    }

    /// Whatever it is offered, and 160 points when asked what it would like,
    /// so the log never sizes the window after its own length.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 480, height: proposal.height ?? 160)
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView, tv.string != text else { return }
        let atEnd = scroll.verticalScroller.map { $0.floatValue > 0.98 } ?? true
            || tv.string.isEmpty || tv.bounds.height <= scroll.contentSize.height
        tv.string = text
        tv.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.textColor = NSColor(white: 0.85, alpha: 1)
        if atEnd { tv.scrollToEndOfDocument(nil) }
    }
}
