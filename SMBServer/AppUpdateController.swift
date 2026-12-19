import SwiftUI

@MainActor @Observable
final class AppUpdateController {
    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var manual = false
    private(set) var checking = false
    private(set) var available: AppUpdate?
    private(set) var status: ServerFailure?
    private(set) var lastChecked = UserDefaults.standard.object(forKey: "AppUpdateLastChecked") as? Date
    var automatic = UserDefaults.standard.bool(forKey: "AppUpdateAutomaticChecks") {
        didSet {
            defaults.set(automatic, forKey: "AppUpdateAutomaticChecks")
            if automatic { checkIfDue() }
        }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        checkIfDue()
    }

    private func checkIfDue() {
        let last = defaults.object(forKey: "AppUpdateLastAttempt") as? Date ?? .distantPast
        if automatic && (last > Date() || Date().timeIntervalSince(last) >= 86400) {
            check(manual: false)
        }
    }

    func check(manual: Bool = true) {
        self.manual = self.manual || manual
        guard !checking else { return }
        checking = true
        status = nil
        defaults.set(Date(), forKey: "AppUpdateLastAttempt")
        Task {
            defer { checking = false; self.manual = false }
            do {
                let update = try await AppUpdate.fetch()
                guard let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                      let number = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
                      let build = Int(number) else { throw URLError(.cannotParseResponse) }
                lastChecked = Date()
                defaults.set(lastChecked, forKey: "AppUpdateLastChecked")
                available = update.isNewer(than: version, build: build) ? update : nil
                if let available {
                    status = ServerFailure("SMBServer %@ (Build %@) is available.", available.version, String(available.build))
                    let id = "\(available.version):\(available.build)"
                    if self.manual || (automatic && defaults.string(forKey: "AppUpdateLastNotified") != id) {
                        defaults.set(id, forKey: "AppUpdateLastNotified")
                        present()
                    }
                } else {
                    status = ServerFailure("SMBServer %@ (Build %@) is up to date.", version, number)
                    if self.manual { present() }
                }
            } catch {
                available = nil
                status = error is URLError && (error as? URLError)?.code == .notConnectedToInternet
                    ? ServerFailure("No internet connection.")
                    : ServerFailure("Could not retrieve valid SMBServer update information. Try again later.")
                if self.manual { present() }
            }
        }
    }

    private func present() {
        let language = AppLanguage.current
        let alert = NSAlert()
        alert.messageText = language.text("App Updates")
        alert.informativeText = status?.description(in: language) ?? ""
        if let available {
            alert.informativeText += "\n\n" + language.text("The download opens in your browser. Finish transfers and stop the server before installing.")
            alert.addButton(withTitle: language.text("Open Download"))
            alert.addButton(withTitle: language.text("Later"))
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(available.downloadURL) }
        } else {
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }
}

struct AppUpdateSettings: View {
    @Bindable var updates: AppUpdateController
    let language: AppLanguage

    var body: some View {
        Section("App Updates") {
            Toggle("Automatically Check for Updates", isOn: $updates.automatic)
            Text("Checks daily while the app is open. You install updates manually.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Check for Updates…") { updates.check() }.disabled(updates.checking)
                if updates.checking { ProgressView().controlSize(.small) }
                if let update = updates.available {
                    Link("Open Download", destination: update.downloadURL)
                }
            }
            if let status = updates.status {
                Text(verbatim: status.description(in: language)).font(.caption)
            }
            if let date = updates.lastChecked {
                LabeledContent("Last Successful Check") {
                    Text(date, format: .dateTime.day().month().year().hour().minute())
                }
            }
        }
    }
}
