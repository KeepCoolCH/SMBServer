import SwiftUI

enum Accounts {
    static var all: [String: String] {
        (try? Storage.load([String: String].self, from: "users")) ?? [:]
    }

    @MainActor static func save(name: String, password: String) async throws {
        guard name.wholeMatch(of: /^[A-Za-z][A-Za-z0-9_]{0,30}$/) != nil,
              !["root","bin","daemon","adm","lp","sync","shutdown","halt","mail","news","uucp","operator","man","postmaster","cron","ftp","sshd","at","squid","xfs","games","cyrus","vpopmail","ntp","smmsp","guest","nobody","hostfiles"].contains(name.lowercased())
        else { throw ServerFailure("Choose an available account name using letters A to Z, digits or underscores. Start with a letter.") }
        guard password.count >= 8 else { throw ServerFailure("The password must contain at least eight characters.") }
        var accounts = all
        if let existing = accounts.keys.first(where: { $0.lowercased() == name.lowercased() }), existing != name {
            throw ServerFailure("The account “%@” already exists. Use this spelling to change its password.", existing)
        }
        guard password.utf8.count < 256, !password.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw ServerFailure("Use a single line under 256 UTF-8 bytes.")
        }
        let digest = try await Samba.accountDigest(password: password)
        guard !Storage.running, all == accounts else {
            throw ServerFailure("Server or account state changed. Try again.")
        }
        accounts[name] = digest
        try Storage.save(accounts, as: "users")
    }
}

struct AccountView: View {
    @Bindable var model: ServerModel
    @State private var name = ""
    @State private var password = ""

    var body: some View {
        Section("Samba Accounts") {
            ForEach(model.users, id: \.self) { user in
                HStack {
                    Label(user, systemImage: "person")
                    Spacer()
                    Button("Change Password") { name = user; password = "" }
                    Button("Remove", role: .destructive) {
                        do {
                            var accounts = Accounts.all
                            accounts[user] = nil
                            try Storage.save(accounts, as: "users")
                            model.users = accounts.keys.sorted()
                            for index in model.settings.shares.indices {
                                let names = model.settings.shares[index].users.split(separator: " ")
                                model.settings.shares[index].users = names.filter { $0.lowercased() != user.lowercased() }.joined(separator: " ")
                            }
                        } catch { model.error = error.localizedDescription }
                    }
                }
            }
        }
        Section(model.users.contains(name) ? model.language.text("Change Password") : model.language.text("Create Account")) {
            TextField("Account Name", text: $name)
            SecureField("Password", text: $password)
            Button("Save") {
                model.savingAccount = true
                Task { @MainActor in
                    defer { model.savingAccount = false }
                    do {
                        try await Accounts.save(name: name, password: password)
                        model.users = Accounts.all.keys.sorted()
                        name = ""
                        password = ""
                    } catch { model.error = error.localizedDescription }
                }
            }
            if model.savingAccount { ProgressView().controlSize(.small) }
        }
    }
}

struct ShareAccounts: View {
    @Binding var users: String
    let accounts: [String]
    let openAccounts: () -> Void

    private var assigned: [String] {
        var seen = Set<String>()
        return users.split(separator: " ").compactMap { name in
            let key = name.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return accounts.first { $0.lowercased() == key } ?? String(name)
        }
    }

    var body: some View {
        let selected = assigned
        let available = accounts.filter { !selected.contains($0) }
        HStack {
            Text("Samba Accounts")
            Spacer()
            Menu {
                ForEach(available, id: \.self) { account in
                    Button(account) {
                        users = (assigned + [account]).joined(separator: " ")
                    }
                }
                if !available.isEmpty { Divider() }
                Button("Create Account", action: openAccounts)
            } label: {
                Label("Add Account", systemImage: "plus")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add Account")
        }
        if selected.isEmpty {
            Text("No accounts assigned").foregroundStyle(.secondary)
        }
        ForEach(selected, id: \.self) { account in
            HStack {
                Label(account, systemImage: accounts.contains(account) ? "person" : "exclamationmark.triangle")
                Spacer()
                Button {
                    users = assigned.filter { $0 != account }.joined(separator: " ")
                } label: {
                    Label("Remove Access", systemImage: "minus.circle")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Remove Access")
            }
        }
    }
}
