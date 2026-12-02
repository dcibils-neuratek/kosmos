// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// The window, as `docs/hostlauncher.html` draws it in the Mac look: the
// machines down the side, the chosen one beside them with its picture, its
// settings, Start and Stop, and its log underneath.

import AppKit
import LauncherCore
import SwiftUI

struct KosmosLauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = LauncherModel()

    var body: some Scene {
        Window(Launcher.name, id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 640)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 960, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About \(Launcher.name)") { About.show() }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Machine…") { model.showNewMachine = true }
                    .keyboardShortcut("n")
                    .disabled(model.machinesFolder == nil)
            }
            CommandGroup(after: .appSettings) {
                Button("Check for a New Version") { Task { await model.checkForUpdate() } }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: LauncherModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started from a terminal, a bare executable is not a foreground
        // application until it says so.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.stopEverything() }
    }
}

enum About {
    static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: Launcher.name,
            .applicationVersion: Launcher.version,
            .version: "",
            .credits: NSAttributedString(
                string: "Downloads Kosmos, tells you when there is a new version, and starts it under QEMU.\n\n"
                    + "Kosmos and this launcher are MIT. QEMU is GPLv2 and is not part of this application: "
                    + "it is the copy installed on this Mac.",
                attributes: [.font: NSFont.systemFont(ofSize: 11)]),
        ])
    }
}

struct ContentView: View {
    @EnvironmentObject var model: LauncherModel

    var body: some View {
        Group {
            if model.machinesFolder == nil {
                FirstRunView()
            } else {
                NavigationSplitView {
                    MachineList()
                        .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
                } detail: {
                    DetailView()
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button { model.showNewMachine = true } label: {
                            Label("New Machine", systemImage: "plus")
                        }
                        .help("Make a new machine from the newest Kosmos")
                    }
                }
            }
        }
        .sheet(isPresented: $model.showNewMachine) { NewMachineSheet() }
        .sheet(isPresented: $model.showUpdate) {
            if let r = model.latest { UpdateSheet(release: r) }
        }
        .sheet(item: $model.editing) { m in SettingsSheet(machine: m) }
        .sheet(isPresented: $model.showQEMUHelp) {
            VStack(alignment: .trailing) {
                QEMUStatus()
                Button("Done") { model.showQEMUHelp = false }.keyboardShortcut(.defaultAction)
            }
            .padding(22)
            .frame(width: 560)
            .onChange(of: model.qemuPath) { if model.qemuPath != nil { model.showQEMUHelp = false } }
        }
        .sheet(isPresented: Binding(get: { model.transfer != nil },
                                    set: { if !$0 { model.cancelTransfer() } })) {
            TransferSheet()
        }
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil },
                                                         set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        }
    }
}

// MARK: First run

struct FirstRunView: View {
    @EnvironmentObject var model: LauncherModel

    var body: some View {
        VStack(spacing: 18) {
            KosmosIcon(size: 72)
            Text("Welcome to \(Launcher.name)").font(.title.weight(.semibold))
            Text("It downloads Kosmos, keeps it up to date and starts it under QEMU. "
                 + "Each machine is a folder with its own disk, and each disk is over a gigabyte.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Machines are kept in").foregroundStyle(.secondary)
                    Text(Places.defaultMachines.path).font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
            .frame(maxWidth: 520)
            QEMUStatus().frame(maxWidth: 520)
            HStack {
                Button("Choose Another Folder…") { model.chooseMachinesFolder() }
                Button("Continue") { model.useMachinesFolder(Places.defaultMachines) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Whether QEMU is here, and how to get it when it is not.
struct QEMUStatus: View {
    @EnvironmentObject var model: LauncherModel

    var body: some View {
        switch model.qemu {
        case .found(let q):
            Label("QEMU \(q.version.description) is installed (\(q.path)).", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        case .tooOld(let q):
            QEMUNeeded(title: "QEMU \(q.version.description) is too old",
                       detail: "Kosmos Launcher needs QEMU \(QEMULocator.minimum) or newer. In Terminal:",
                       lines: [QEMULocator.brewInstall.replacingOccurrences(of: "install", with: "upgrade")])
        case .missing(let brew):
            if brew != nil {
                QEMUNeeded(title: "QEMU is not installed",
                           detail: "Kosmos runs in QEMU, which is not part of this application. "
                               + "Install it with Homebrew, in Terminal:",
                           lines: [QEMULocator.brewInstall])
            } else {
                QEMUNeeded(title: "QEMU is not installed",
                           detail: "Kosmos runs in QEMU, which is installed with Homebrew. "
                               + "Homebrew is not on this Mac either, so in Terminal, first Homebrew, then QEMU:",
                           lines: [QEMULocator.homebrewInstall, QEMULocator.brewInstall])
            }
        }
    }
}

struct QEMUNeeded: View {
    @EnvironmentObject var model: LauncherModel
    var title: String
    var detail: String
    var lines: [String]

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: "exclamationmark.triangle").font(.headline)
                Text(detail).fixedSize(horizontal: false, vertical: true)
                ForEach(lines, id: \.self) { line in
                    HStack {
                        Text(line).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            .lineLimit(3)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(line, forType: .string)
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                }
                HStack {
                    Spacer()
                    Button("Check Again") { model.findQEMU() }
                }
            }
            .padding(6)
        }
    }
}

/// The machine's mark, as the mockup draws it, where there is no picture.
struct KosmosIcon: View {
    var size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24)
            .fill(LinearGradient(colors: [Color(red: 0.24, green: 0.36, blue: 0.84),
                                          Color(red: 0.11, green: 0.17, blue: 0.42)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay(Text("K").font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white))
    }
}
