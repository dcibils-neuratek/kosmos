// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The sheets: a new machine, a machine's settings, a new version, and a
// download in progress.

import AppKit
import LauncherCore
import SwiftUI

struct NewMachineSheet: View {
    @EnvironmentObject var model: LauncherModel
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    /// nil until the person chooses: then the release's own suggestion.
    @State private var chosen: Architecture?

    func architecture(_ r: Release) -> Architecture { chosen ?? model.newMachineArchitecture(r) }

    /// "ARM (runs at full speed on this Mac)", "x86-64 (emulated)".
    func label(_ a: Architecture) -> String {
        a.displayName + (model.host.emulates(a) ? " (emulated)" : " (runs at full speed on this Mac)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Machine").font(.title2.weight(.semibold))
            TextField("Name", text: $name, prompt: Text(model.machines.isEmpty ? "Everyday" : "Machine"))
                .textFieldStyle(.roundedBorder)
            if let r = model.latest, r.architectures.count > 1 {
                Picker("Processor", selection: Binding(get: { architecture(r) }, set: { chosen = $0 })) {
                    ForEach(r.architectures, id: \.self) { Text(label($0)).tag($0) }
                }
                Text("It cannot be changed later: the applications on a machine's disk are built for its processor.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let r = model.latest {
                Text("It gets Kosmos \(r.version.description): a download of \(sizeText(r.newMachineBytes(for: architecture(r)))), "
                     + "unless it is already here, checked against the sums the release was published with. "
                     + "Its disk is made from the release's /Home, with nothing of anybody's own on it.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.releaseError ?? "Asking GitHub for the newest release…")
                    .foregroundStyle(.secondary)
                Button("Try Again") { Task { await model.checkForUpdate() } }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Make Machine") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    dismiss()
                    guard let r = model.latest else { return }
                    model.newMachine(named: n.isEmpty ? (model.machines.isEmpty ? "Everyday" : "Machine") : n,
                                     architecture: architecture(r))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.latest == nil)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

struct SettingsSheet: View {
    enum Page: String, CaseIterable { case machine = "Machine", screen = "Screen", disk = "Disk",
                                           devices = "Devices", advanced = "Advanced" }

    @EnvironmentObject var model: LauncherModel
    @Environment(\.dismiss) var dismiss
    let machine: Machine
    @State private var s: MachineSettings
    @State private var page: Page = .machine
    @State private var width = ""
    @State private var height = ""
    @State private var ownSize = true
    @State private var vncOn = false
    @State private var sshOn = false
    @State private var vncPort = "5901"
    @State private var sshPort = "2222"

    init(machine: Machine) {
        self.machine = machine
        let s = machine.record.settings
        _s = State(initialValue: s)
        _ownSize = State(initialValue: s.screen == nil)
        _width = State(initialValue: "\(s.screen?.width ?? 1920)")
        _height = State(initialValue: "\(s.screen?.height ?? 1080)")
        _vncOn = State(initialValue: s.vncPort != nil)
        _sshOn = State(initialValue: s.sshPort != nil)
        _vncPort = State(initialValue: "\(s.vncPort ?? 5901)")
        _sshPort = State(initialValue: "\(s.sshPort ?? 2222)")
    }

    var edited: MachineSettings {
        var e = s
        e.name = e.name.trimmingCharacters(in: .whitespaces)
        e.screen = ownSize ? nil : ScreenSize(width: Int(width) ?? 0, height: Int(height) ?? 0)
        e.vncPort = vncOn ? Int(vncPort) ?? 0 : nil
        e.sshPort = sshOn ? Int(sshPort) ?? 0 : nil
        return e
    }

    var host: HostInfo { model.host }
    var running: Bool { model.isRunning(machine) }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 440)
            .padding(12)
            Divider()

            Form {
                switch page {
                case .machine: machinePage
                case .screen: screenPage
                case .disk: diskPage
                case .devices: devicesPage
                case .advanced: advancedPage
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 300)

            let problems = edited.problems(on: host)
            if running || !problems.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    if running { Text("The machine is running: changes apply the next time it starts.") }
                    ForEach(problems, id: \.self) { Text($0).foregroundStyle(.red) }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.saveSettings(machine, edited)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!problems.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 620)
        .navigationTitle("\(machine.name) - Settings")
    }

    @ViewBuilder var machinePage: some View {
        TextField("Name", text: $s.name).disabled(running)
        LabeledContent("Memory") {
            VStack(alignment: .trailing, spacing: 2) {
                Stepper("\(s.memoryGB) GB of \(host.memoryGB) GB on this computer",
                        value: $s.memoryGB, in: 1...max(1, host.memoryGB * 2))
                if let w = edited.memoryWarning(on: host) {
                    Text(w).font(.caption).foregroundStyle(.orange)
                }
            }
        }
        LabeledContent("Processors") {
            Stepper("\(s.processors) of \(host.cores)", value: $s.processors, in: 1...max(1, host.cores))
        }
        Picker("Start at", selection: $s.startAt) {
            Text("The desktop").tag(MachineSettings.StartAt.desktop)
            Text("The prompt").tag(MachineSettings.StartAt.prompt)
        }
    }

    @ViewBuilder var screenPage: some View {
        Toggle("Kosmos chooses the screen size", isOn: $ownSize)
        if !ownSize {
            LabeledContent("Screen size") {
                VStack(alignment: .trailing, spacing: 6) {
                    HStack {
                        TextField("Width", text: $width).frame(width: 70)
                        Text("×")
                        TextField("Height", text: $height).frame(width: 70)
                        Menu("Common") {
                            ForEach(ScreenSize.common, id: \.self) { c in
                                Button("\(c.width) × \(c.height)") { width = "\(c.width)"; height = "\(c.height)" }
                            }
                        }
                        .fixedSize()
                    }
                    Text("Any size from 640 × 480 to 7680 × 4320").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        Toggle("Open a window", isOn: $s.window)
        if s.window {
            Toggle("Scale to fit the window", isOn: $s.scaleToFit)
            Toggle("Full screen", isOn: $s.fullScreen)
            Picker("Display", selection: $s.display) {
                Text("ramfb").tag(MachineSettings.Display.ramfb)
                Text("virtio-gpu")
                    .tag(MachineSettings.Display.virtioGPU)
            }
        } else {
            Text("Without a window only the console runs, in the log below the machine. There is no sound.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder var diskPage: some View {
        LabeledContent("Disk") {
            Text([machine.diskBytes.map { sizeText($0) }, machine.diskBytesUsedHere.map { "\(sizeText($0)) on this Mac" }]
                .compactMap { $0 }.joined(separator: ", "))
        }
        Text("Making the disk larger needs Kosmos to grow its filesystem, which it cannot do yet. "
             + "A machine's disk is the size its release made it.")
            .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder var devicesPage: some View {
        Toggle("Sound", isOn: $s.sound).disabled(!s.window)
        Toggle("Network", isOn: $s.network)
        if s.network {
            Section("From this computer") {
                HStack {
                    Toggle("VNC, Kosmos's screen", isOn: $vncOn)
                    Spacer()
                    Text("on port")
                    TextField("", text: $vncPort).frame(width: 64).disabled(!vncOn)
                }
                HStack {
                    Toggle("SSH, Kosmos's command line", isOn: $sshOn)
                    Spacer()
                    Text("on port")
                    TextField("", text: $sshPort).frame(width: 64).disabled(!sshOn)
                }
                Text("On this Mac only. Turn the server on in Kosmos's Servers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder var advancedPage: some View {
        Picker("Runs on", selection: $s.accelerator) {
            Text("Automatic").tag(MachineSettings.Accelerator.automatic)
            Text("Emulation always").tag(MachineSettings.Accelerator.emulation)
        }
        LabeledContent("Processor") { Text(s.architecture.displayName) }
        if host.emulates(s.architecture) {
            Text("This Mac's processor is not an \(s.architecture.displayName), so QEMU emulates one: "
                 + "slower than the machine, and fast enough to use. The processor was chosen when the machine "
                 + "was made, and cannot change: the applications on its disk are built for it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Automatic uses this Mac's hardware acceleration (HVF), and starts again under emulation if QEMU refuses it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Toggle("A release's menus (Sandboxes, Linux and Automations left out)", isOn: $s.release)
    }
}

struct UpdateSheet: View {
    @EnvironmentObject var model: LauncherModel
    @Environment(\.dismiss) var dismiss
    let release: Release

    var names: String {
        let n = model.outOfDate.map { "\u{201C}\($0.name)\u{201D}" }
        switch n.count {
        case 0: return ""
        case 1: return n[0]
        default: return n.dropLast().joined(separator: ", ") + " and " + n.last!
        }
    }

    var oldest: String {
        model.outOfDate.compactMap(\.record.version).min()?.description ?? "?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Kosmos \(release.version.description)").font(.title.weight(.semibold))
            Text([release.published.map { "Published \($0.formatted(date: .long, time: .omitted))." },
                  "You have \(oldest) on \(names)."].compactMap { $0 }.joined(separator: " "))
                .foregroundStyle(.secondary)

            if !release.noteItems.isEmpty {
                Text("New since \(oldest)").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(release.noteItems, id: \.self) {
                            // The notes are Markdown; `code` and **bold** read as such.
                            Text(LocalizedStringKey("• " + $0)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            } else if !release.notes.isEmpty {
                ScrollView { Text(release.notes).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 180)
            }

            if release.hasPackages {
                Text("Your files on /Home stay as they are. JetSki, Music, Video and Flight are brought up to date "
                     + "the next time each machine starts.")
            } else {
                Text("Your files on /Home stay as they are. The applications installed on /Home - JetSki, Music, "
                     + "Video and Flight - were built for the old version and may need reinstalling in Kosmos's "
                     + "Packages once it starts, because this release does not publish them for the launcher.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Download: \(sizeText(model.updateBytes(release))). The old version is kept until the new one has reached the desktop once.")
                .foregroundStyle(.secondary)
            if model.outOfDate.contains(where: model.isRunning) {
                Text("A machine that is running now is updated after it stops: choose Download and Update again then.")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Button("Later") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Skip This Version") { model.skip(release) }
                Spacer()
                Button("Download and Update") { model.update(release) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.outOfDate.allSatisfy(model.isRunning))
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

struct TransferSheet: View {
    @EnvironmentObject var model: LauncherModel

    var body: some View {
        if let t = model.transfer {
            VStack(alignment: .leading, spacing: 14) {
                Text("Downloading Kosmos \(t.release.version.description)").font(.title3.weight(.semibold))
                ForEach(t.files, id: \.self) { name in fileRow(t, name) }
                HStack {
                    Text("Checksums").frame(width: 150, alignment: .leading)
                    Text("SHA256SUMS, published with the release").foregroundStyle(.secondary)
                    Spacer()
                }
                if let u = t.unpacking {
                    VStack(alignment: .leading) {
                        Text("Making the disk")
                        ProgressView(value: u)
                    }
                }
                if let f = t.failure {
                    Text(f).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                Text("If a file's checksum is wrong it is thrown away and downloaded again, and nothing on your machines is changed.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    if t.unpacking == nil {
                        Button(t.paused || t.failure != nil ? "Resume" : "Pause") { model.pauseOrResume() }
                    }
                    Button(t.paused || t.failure != nil ? "Close" : "Cancel") { model.cancelTransfer() }
                        .disabled(t.unpacking != nil)
                }
            }
            .padding(24)
            .frame(width: 520)
            .interactiveDismissDisabled()
        }
    }

    func fileRow(_ t: Transfer, _ name: String) -> some View {
        let label = name.hasSuffix(".bin") || name.hasSuffix(".elf") ? "The system" : name.hasSuffix(".img.gz") ? "/Home" : name
        let p = t.progress
        let isCurrent = p?.file == name
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).frame(width: 150, alignment: .leading)
                if t.checked.contains(name) {
                    Label("checked", systemImage: "checkmark").foregroundStyle(.green)
                    Text("\(name) · \(sizeText(t.release.assets.first { $0.name == name }?.size ?? 0))")
                        .foregroundStyle(.secondary).lineLimit(1)
                } else if isCurrent, let f = p?.current.fraction {
                    ProgressView(value: f)
                    Text("\(Int(f * 100))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                } else {
                    Text("waiting").foregroundStyle(.secondary)
                }
                Spacer()
            }
            if isCurrent, !t.checked.contains(name), let c = p?.current {
                Text(detail(name, c, paused: t.paused))
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 158)
            }
        }
    }

    func detail(_ name: String, _ c: DownloadProgress, paused: Bool) -> String {
        var parts = [name, "\(sizeText(c.received)) of \(sizeText(c.total ?? 0))"]
        if paused { parts.append("paused") } else {
            if c.bytesPerSecond > 0 { parts.append("\(sizeText(Int64(c.bytesPerSecond)))/s") }
            if let left = c.secondsLeft {
                parts.append(left < 2 ? "a moment left"
                             : left < 60 ? "about \(Int(left)) seconds left"
                             : "about \(Int(left / 60) + 1) minutes left")
            }
        }
        return parts.joined(separator: " · ")
    }
}
