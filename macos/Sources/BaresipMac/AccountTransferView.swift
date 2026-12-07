import SwiftUI
import UniformTypeIdentifiers

struct AccountTransferRequest: Identifiable {
    enum Operation {
        case export([SIPAccount])
        case importFile(Data)
    }
    let id = UUID()
    let operation: Operation
}

struct AccountArchiveFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw AppError.message("The export file could not be read.")
        }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct AccountTransferView: View {
    let request: AccountTransferRequest
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var issue: String?
    @State private var working = false
    @State private var archive: AccountArchive?
    @State private var file = AccountArchiveFile(data: Data())
    @State private var saving = false
    @State private var importedCount: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch request.operation {
            case .export(let accounts): exportForm(accounts)
            case .importFile(let data): importForm(data)
            }
            if working { ProgressView("Preparing accounts…").controlSize(.small) }
            if let issue { Text(issue).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button(importedCount == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(working)
                Spacer()
                actionButton
            }
        }
        .padding(24).frame(width: 560)
        .interactiveDismissDisabled(working)
        .fileExporter(isPresented: $saving, document: file, contentType: .json, defaultFilename: "Baresip-Accounts-\(Date().formatted(.iso8601.year().month().day()))") { result in
            switch result {
            case .success:
                store.note("Account export saved. Use Import accounts on the other Mac.")
                dismiss()
            case .failure(let error): issue = error.localizedDescription
            }
        }
    }

    private func exportForm(_ accounts: [SIPAccount]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Export accounts", systemImage: "square.and.arrow.up").font(.title2.weight(.semibold))
            Text("Includes SIP passwords, connection settings, codec priority and default headers. Use this file with Import accounts on your other Mac.").foregroundStyle(.secondary)
            accountList(accounts)
            SecureField("Export password (at least 10 characters)", text: $password)
            SecureField("Confirm export password", text: $confirmation)
            if !confirmation.isEmpty && password != confirmation {
                Text("Export passwords do not match.").font(.caption).foregroundStyle(.orange)
            }
            Text("The file is encrypted with this password. You will need it to import the accounts.")
                .font(.caption).foregroundStyle(.secondary)
        }.textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private func importForm(_ data: Data) -> some View {
        Label("Import accounts", systemImage: "square.and.arrow.down").font(.title2.weight(.semibold))
        if let importedCount {
            Text("Imported \(importedCount) account\(importedCount == 1 ? "" : "s").").font(.headline)
            Text("Use Connect beside an account to register it.").foregroundStyle(.secondary)
        } else if let archive {
            let newCount = store.newAccounts(in: archive).count
            accountList(archive.entries.map(\.account))
            Text("\(newCount) new · \(archive.entries.count - newCount) already configured")
                .font(.headline)
            Text("Existing SIP accounts are skipped. Imported accounts start offline.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Enter the password used to encrypt this account export.").foregroundStyle(.secondary)
            SecureField("Export password", text: $password).textFieldStyle(.roundedBorder)
                .onSubmit { unlock(data) }
        }
    }

    private func accountList(_ accounts: [SIPAccount]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(accounts, id: \.aor) { account in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.displayName).font(.callout.weight(.semibold))
                        Text(account.aor).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.frame(maxHeight: 180)
    }

    @ViewBuilder private var actionButton: some View {
        switch request.operation {
        case .export(let accounts):
            Button("Save export…") { export(accounts) }.keyboardShortcut(.defaultAction)
                .disabled(working || password.count < 10 || password != confirmation)
        case .importFile(let data):
            if importedCount == nil {
                if let archive {
                    let count = store.newAccounts(in: archive).count
                    Button("Import \(count) account\(count == 1 ? "" : "s")") {
                        do { importedCount = try store.importAccounts(archive) }
                        catch { issue = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction)
                        .disabled(working || store.busy || !store.calls.isEmpty || count == 0)
                } else {
                    Button("Unlock") { unlock(data) }.keyboardShortcut(.defaultAction)
                        .disabled(working || password.isEmpty)
                }
            }
        }
    }

    private func export(_ accounts: [SIPAccount]) {
        issue = nil
        do {
            let archive = try store.accountArchive(for: accounts)
            let exportPassword = password
            working = true
            Task {
                do {
                    let data = try await Task.detached { try archive.encrypted(password: exportPassword) }.value
                    file = AccountArchiveFile(data: data)
                    saving = true
                } catch { issue = error.localizedDescription }
                working = false
            }
        } catch { issue = error.localizedDescription }
    }

    private func unlock(_ data: Data) {
        guard !working, !password.isEmpty else { return }
        let exportPassword = password
        issue = nil
        working = true
        Task {
            do {
                archive = try await Task.detached { try AccountArchive.decrypt(data, password: exportPassword) }.value
                password = ""
            } catch { issue = error.localizedDescription }
            working = false
        }
    }
}
