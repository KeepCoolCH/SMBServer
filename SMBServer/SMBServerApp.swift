import SwiftUI
import Network
import NetFS
import ServiceManagement

struct Settings: Codable {
    var shares: [Share] = []
    var interfaces: Set<String> = []
    var multichannel = true

    var customPort: UInt16?
    var port: UInt16 { customPort ?? 445 }

    func configuration(native: Bool = false) throws -> String {
        var lines = ["[global]", "    server role = standalone server", "    map to guest = Never",
                     "    server multi channel support = " + (multichannel ? "yes" : "no")]
        if multichannel {
            lines.append("    force:server multi channel support = yes")
        }
        if native {
            guard !shares.isEmpty else { throw ServerFailure("Add a folder first.") }
            let serverName = Bonjour.localName.prefix(15).uppercased()
            lines += [
                "    passdb backend = smbpasswd:\(Storage.file("private/passdb").path)",
                "    force user = \(NSUserName())",
                "    follow symlinks = no",
                "    force directory mode = 0700",
                "    force create mode = 0600",
                "    server signing = mandatory",
                "    netbios name = \(serverName)",
                "    smb ports = \(port)",
                "    disable spoolss = yes",
                "    load printers = no",
                "    printing = bsd",
                "    printcap name = /dev/null",
                "    private dir = \(Storage.file("private").path)",
                "    lock directory = \(Storage.file("locks").path)",
                "    state directory = \(Storage.file("state").path)",
                "    cache directory = \(Storage.file("cache").path)",
                "    pid directory = \(Storage.file("pid").path)",
                "    ncalrpc dir = \(Storage.file("rpc").path)",
                "    log file = \(Storage.file("samba.log").path)"
            ]
        }
        if !interfaces.isEmpty {
            let entries: String
            if multichannel {
                entries = try Bridge.sambaInterfaces(for: interfaces)
            } else if native {
                entries = try Bridge.ipv4Addresses(for: interfaces).joined(separator: " ")
            } else {
                entries = interfaces.sorted().joined(separator: " ")
            }
            lines.append("    interfaces = " + (native ? "" : "lo0 ") + entries)
            if !native { lines.append("    bind interfaces only = yes") }
        }
        if shares.contains(where: { $0.backups }) {
            lines.append("    vfs objects = fruit streams_xattr")
        }
        var names: Set<String> = ["global", "homes", "printers", "ipc$"]
        for share in shares {
            let users = share.grants.map(\.id)
            guard share.name.wholeMatch(of: /^[a-zA-Z0-9_][a-zA-Z0-9_ .-]{0,79}$/) != nil,
                  !share.name.hasSuffix(" "), names.insert(share.name.lowercased()).inserted,
                  !users.isEmpty, users.allSatisfy({ $0.wholeMatch(of: /^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$/) != nil }),
                  share.path.rangeOfCharacter(from: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "%\\\""))) == nil,
                  !share.path.hasSuffix(" ") else {
                throw ServerFailure("Check “%@”. Each share needs a unique name, a valid path and at least one Samba account. Use letters A to Z, digits, periods, hyphens or underscores.", share.name)
            }
            if native && !Set(users).isSubset(of: Accounts.all.keys.map { $0.lowercased() }) {
                throw ServerFailure("Unknown account for %@", share.name)
            }
            if share.backups && share.hasReaders {
                throw ServerFailure("Time Machine requires write access for every assigned account.")
            }
            lines += ["", "[\(share.name)]", "    path = \(share.path)"]
            lines += share.permissionLines
            if share.backups {
                lines += ["    fruit:time machine = yes", "    fruit:time machine max size = \(share.quota)G"]
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

@MainActor @Observable
final class ServerModel {
    var language = AppLanguage.current {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "interfaceLanguage") }
    }
    let updates = AppUpdateController()
    var savingAccount = false
    var users = Accounts.all.keys.sorted()
    private var preparing = false
    private var stopPending = false
    private var launching: Process?
    var running = Storage.running
    var startOnLaunch = UserDefaults.standard.bool(forKey: "startServerOnLaunch") {
        didSet { UserDefaults.standard.set(startOnLaunch, forKey: "startServerOnLaunch") }
    }
    var startup = Startup.enabled
    var helperReady = Startup.service.status == .enabled
    var report = Report()
    var settings = Settings() {
        didSet {
            do { try Storage.save(settings, as: "server") }
            catch { self.error = error.localizedDescription }
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: "settings")
            }
        }
    }
    var interfaces: [String] = []
    private(set) var bonjourHost = Bonjour.localName + ".local"
    private(set) var connectionIPs: [String] = []

    private func refreshAddresses() {
        let host = Bonjour.localName + ".local"
        if host != bonjourHost { bonjourHost = host }
        let selected = settings.interfaces
        let addresses = (try? Bridge.ipv4Addresses(for: selected)) ?? []
        let visible = addresses.filter { !$0.hasPrefix("127.") }
        if visible != connectionIPs { connectionIPs = visible }
    }

    var error: String?
    private let monitor = NWPathMonitor()

    init() {
        if let data = UserDefaults.standard.data(forKey: "settings") {
            do { settings = try JSONDecoder().decode(Settings.self, from: data) }
            catch { self.error = error.localizedDescription }
        }
        updates.start()
        refreshAddresses()
        monitor.pathUpdateHandler = { [weak self] path in
            let names = path.availableInterfaces.map(\.name)
            Task { @MainActor in self?.interfaces = names }
        }
        monitor.start(queue: .main)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAddresses()
                if self?.preparing == true { return }
                let locked = Storage.running
                if !locked && self?.launching?.isRunning == true { return }
                self?.launching = nil
                self?.running = locked
                self?.helperReady = Startup.service.status == .enabled
                if let status = try? Storage.load(Report.self, from: "status") {
                    self?.report = !locked && (status.isActive || status.message == "starting") ? Report() : status
                }
            }
        }
        if startOnLaunch && !settings.shares.isEmpty && error == nil {
            startServer()
        }
    }

    private func startServer() {
        guard !preparing, !Storage.running, launching?.isRunning != true else { return }
        preparing = true
        stopPending = false
        running = true
        report = Report(message: "starting")
        Task { @MainActor in
            defer {
                preparing = false
                running = Storage.running || launching?.isRunning == true
                if !running { report = Report() }
            }
            do {
                _ = try settings.configuration(native: true)
                try Storage.save(settings, as: "server")
                if settings.port == 445 {
                    try await Startup.prepare()
                }
                guard !stopPending, !Storage.running else { return }
                let process = Process()
                process.executableURL = Bundle.main.executableURL
                if Storage.stopRequested { try FileManager.default.removeItem(at: Storage.file("stop")) }
                process.arguments = ["--serve", "--from-app"]
                try process.run()
                launching = process
            } catch {
                if !stopPending { self.error = error.localizedDescription }
            }
        }
    }

    func toggle() {
        if preparing {
            stopPending = true
        } else if Storage.running || launching?.isRunning == true {
            do { try Data().write(to: Storage.file("stop")) }
            catch { self.error = error.localizedDescription }
        } else {
            startServer()
        }
    }

    var mounting = false

    func connectLocally(to share: Share) {
        guard let address = connectionIPs.first else { return }
        var target = URLComponents()
        target.scheme = "smb"
        target.host = address
        let port = report.port ?? settings.port
        if port != 445 { target.port = Int(port) }
        target.path = "/" + share.name
        let accounts = share.grants.map(\.name)
        if accounts.count == 1 { target.user = accounts[0] }
        guard let url = target.url else { return }
        mounting = true
        let options = NSMutableDictionary(dictionary: ["AllowLoopback": true, "UIOption": "AllowUI"])
        var request: AsyncRequestID?
        let result = NetFSMountURLAsync(url as CFURL, nil, nil, nil, options, nil, &request, .main) { status, _, paths in
            Task { @MainActor in
                self.mounting = false
                if let path = (paths as? [String])?.first {
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                } else if status != 0 && status != ECANCELED && status != -128 {
                    self.error = NSError(domain: NSPOSIXErrorDomain, code: Int(status)).localizedDescription
                }
            }
        }
        if result != 0 {
            mounting = false
            error = NSError(domain: NSPOSIXErrorDomain, code: Int(result)).localizedDescription
        }
    }

    func addFolder() -> UUID? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let share = Share(name: url.lastPathComponent, path: url.path)
        settings.shares.append(share)
        return share.id
    }

    func export() {
        do {
            let content = try settings.configuration()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "smb.conf"
            if panel.runModal() == .OK, let url = panel.url {
                try content.write(to: url, atomically: true, encoding: .utf8)
            }
        } catch { self.error = error.localizedDescription }
    }
}

@main
enum Entry {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--listener") {
            guard let path = Bundle.main.executablePath else { exit(1) }
            var child: pid_t = 0
            let owner = startBootWorker(path, &child)
            if child > 0 {
                DispatchQueue.global().async { [child] in
                    _ = waitpid(child, nil, 0)
                }
            }
            guard owner >= 501 else { exit(1) }
            let provider = SocketProvider(owner: owner)
            withExtendedLifetime(provider) { RunLoop.main.run() }
            exit(0)
        }
        let boot = arguments.contains("--boot")
        if boot && !Startup.shouldStartAtBoot() { exit(0) }
        if arguments.contains("--serve") || boot {
            guard getuid() != 0 else { exit(1) }
            Task { @MainActor in await Service().run() }
            RunLoop.main.run()
        } else {
            UserDefaults.standard.register(defaults: ["startServerOnLaunch": true])
            SMBServerApp.main()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        sender.setActivationPolicy(.accessory)
        return false
    }
}

struct SMBServerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = ServerModel()

    var body: some Scene {
        Window("SMBServer", id: "main") {
            Dashboard(model: model)
                .environment(\.locale, model.language.locale)
                .onAppear {
                    if NSApp.activationPolicy() != .regular {
                        NSApp.setActivationPolicy(.regular)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
        }
        .defaultSize(width: 870, height: 560)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(model.language.text("Check for Updates…")) { model.updates.check() }
                    .disabled(model.updates.checking)
            }
        }
        MenuBarExtra("SMBServer", image: model.running ? "ShareRunning" : "ShareStopped") {
            ServerMenu(model: model)
        }
    }
}

struct ServerMenu: View {
    let model: ServerModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            Text("\(model.report.title(in: model.language)) · \(model.language.text("Shares")) \(model.settings.shares.count)")
            Button(model.running ? model.language.text("Stop Server") : model.language.text("Start Server")) { model.toggle() }.disabled(model.savingAccount)
            Button(model.language.text("Open SMBServer")) {
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button(model.language.text("Check for Updates…")) { model.updates.check() }
                .disabled(model.updates.checking)
            Divider()
            Button(model.language.text("Quit")) { NSApp.terminate(nil) }
        }
    }
}

enum Destination: Hashable {
    case overview, accounts, network, share(UUID)
}

struct Dashboard: View {
    @Bindable var model: ServerModel
    @State private var selection: Destination? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Overview", systemImage: "server.rack").tag(Destination.overview)
                Label("Accounts", systemImage: "person.2").tag(Destination.accounts)
                Label("Network", systemImage: "network").tag(Destination.network)
                Section("Shares") {
                    ForEach(model.settings.shares) { share in
                        Label(share.name.isEmpty ? model.language.text("Untitled") : share.name,
                              systemImage: share.backups ? "clock.arrow.circlepath" : "folder")
                            .tag(Destination.share(share.id))
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        if let id = model.addFolder() { selection = .share(id) }
                    } label: { Label("Add Folder", systemImage: "plus") }
                    .disabled(model.running)
                    Divider()
                    VStack(alignment: .leading, spacing: 3) {
                        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                            Text(verbatim: version).font(.caption.bold())
                        }
                        Text(verbatim: "Developed by Kevin Tobler -")
                        Link("www.kevintobler.ch", destination: URL(string: "https://www.kevintobler.ch")!)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            Form {
                switch selection {
                case .accounts:
                    AccountView(model: model).disabled(model.running || model.savingAccount)
                case .network:
                    Section("SMB") {
                        TextField("TCP Port", value: Binding(get: { Int(model.settings.port) }, set: {
                            if $0 == 445 || (1024...65535).contains($0) { model.settings.customPort = UInt16($0) }
                        }), format: .number.grouping(.never))
                        Text("Port 445 needs one-time approval in Login Items. You can also use ports 1024 to 65535.").foregroundStyle(.secondary)
                        Toggle("SMB Multichannel", isOn: $model.settings.multichannel)
                    }
                    Section("Network Interfaces") {
                        ForEach(model.settings.interfaces.union(model.interfaces).subtracting(["lo0"]).sorted(), id: \.self) { name in
                            Toggle(model.interfaces.contains(name) ? name : name + " (offline)", isOn: Binding {
                                model.settings.interfaces.contains(name)
                            } set: { enabled in
                                var selected = model.settings.interfaces.subtracting(["lo0"])
                                if enabled { selected.insert(name) }
                                else { selected.remove(name) }
                                model.settings.interfaces = selected
                            })
                        }
                        if model.settings.interfaces == ["lo0"] {
                            Text("Access is currently limited to this Mac.")
                            Button("Use All Interfaces") { model.settings.interfaces = [] }
                        } else {
                            Text("Samba uses all interfaces when none are selected.").foregroundStyle(.secondary)
                        }
                    }
                case .share(let id):
                    ForEach($model.settings.shares) { $share in
                        if share.id == id {
                            Section("Share") {
                                TextField("Name", text: $share.name)
                                LabeledContent("Folder", value: share.path)
                                ShareAccounts(share: $share, accounts: model.users) {
                                    selection = .accounts
                                }
                            }
                            Section("Time Machine") {
                                Toggle("Allow Backups", isOn: $share.backups)
                                    .disabled(share.hasReaders && !share.backups)
                                if share.hasReaders || share.backups {
                                    Text("Time Machine requires write access for every assigned account.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if share.backups {
                                    Stepper(value: $share.quota, in: 10...100000, step: 10) {
                                        LabeledContent("Reported Capacity", value: "\(share.quota) GB")
                                    }
                                }
                            }
                            Button("Remove Share", role: .destructive) {
                                selection = .overview
                                model.settings.shares.removeAll { $0.id == id }
                            }
                        }
                    }
                default:
                    Section {
                        Picker("Language", selection: $model.language) {
                            Text(verbatim: AppLanguage.english.displayName).tag(AppLanguage.english)
                            Text(verbatim: AppLanguage.german.displayName).tag(AppLanguage.german)
                        }
                    }
                    Section("SMBServer") {
                        HStack {
                            Label(model.report.title(in: model.language), systemImage: "server.rack")
                            Spacer()
                            Button(model.running ? model.language.text("Stop") : model.language.text("Start")) { model.toggle() }.disabled(model.savingAccount)
                                .buttonStyle(.borderedProminent)
                        }
                        let port = model.running ? model.report.port ?? model.settings.port : model.settings.port
                        let suffix = port == 445 ? "" : ":\(port)"
                        LabeledContent("Bonjour", value: "smb://\(model.bonjourHost)\(suffix)")
                            .textSelection(.enabled)
                        ForEach(model.connectionIPs, id: \.self) { ip in
                            LabeledContent("IPv4", value: "smb://\(ip)\(suffix)")
                                .textSelection(.enabled)
                        }
                        Toggle("Start Server on App Launch", isOn: $model.startOnLaunch)
                        Toggle("Start at System Boot", isOn: Binding(get: { model.startup }, set: { enabled in
                            Task { @MainActor in
                                do {
                                    if enabled {
                                        _ = try model.settings.configuration(native: true)
                                        try Storage.save(model.settings, as: "server")
                                    }
                                    try await Startup.set(enabled)
                                    model.startup = enabled
                                } catch { model.error = error.localizedDescription }
                            }
                        }))
                        if model.settings.port == 445 && !model.running && (!model.helperReady || model.report.failure?.key.contains("SMB helper") == true) {
                            Button("Set Up SMB Helper") {
                                Task { @MainActor in
                                    do { try await Startup.prepare(repair: true) }
                                    catch { model.error = error.localizedDescription }
                                }
                            }
                        }
                        LabeledContent("Configured Shares", value: String(model.settings.shares.count))
                        LabeledContent("Multichannel", value: model.settings.multichannel ? model.language.text("Enabled") : model.language.text("Disabled"))
                    }
                    if model.running && model.report.isActive {
                        Section("Connect from This Mac") {
                            ForEach(model.settings.shares) { share in
                                HStack {
                                    Label(share.name, systemImage: "folder")
                                    Spacer()
                                    Button("Connect") { model.connectLocally(to: share) }
                                        .disabled(model.mounting || model.connectionIPs.isEmpty)
                                }
                            }
                        }
                    }
                    Section("Connections") {
                        LabeledContent("Received", value: rate(model.report.received))
                        LabeledContent("Sent", value: rate(model.report.sent))
                        if model.report.clients.isEmpty { Text("No clients connected").foregroundStyle(.secondary) }
                        ForEach(model.report.clients, id: \.self) { ip in
                            Label(ip, systemImage: "desktopcomputer")
                        }
                    }
                    AppUpdateSettings(updates: model.updates, language: model.language)
                    Section("Configuration") {
                        Text("Choose a folder and use + to grant access to Samba accounts. Settings are saved locally.")
                        Button("Export smb.conf…") { model.export() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(model.running && selection != .overview)
            .safeAreaInset(edge: .bottom) {
                if model.running && selection != .overview {
                    Button("Stop Server to Edit") { model.toggle() }.disabled(model.savingAccount).padding()
                }
            }
        }
        .frame(minWidth: 720, minHeight: 460)
        .alert("SMBServer", isPresented: Binding(get: { model.error != nil }, set: { _ in model.error = nil })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
}


func rate(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .decimal) + "/s"
}
