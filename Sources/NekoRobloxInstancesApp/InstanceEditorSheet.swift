import SwiftUI
import NekoRobloxInstancesCore

enum EditorTarget: Identifiable {
    case add(nextNumber: Int)
    case edit(InstanceRow)

    var id: String {
        switch self {
        case .add(let nextNumber): return "add-\(nextNumber)"
        case .edit(let row): return "edit-\(row.number)"
        }
    }
}

struct InstanceEditorSheet: View {
    let target: EditorTarget
    let onClose: () -> Void
    @EnvironmentObject private var model: AppViewModel

    @SwiftUI.State private var name: String = ""
    @SwiftUI.State private var account: String = ""
    @SwiftUI.State private var notes: String = ""
    @SwiftUI.State private var validationMessage: String?
    @SwiftUI.State private var showDeleteConfirmation = false

    private var isEditing: Bool {
        if case .edit = target { return true }
        return false
    }

    private var editingRow: InstanceRow? {
        if case .edit(let row) = target { return row }
        return nil
    }

    private var title: String {
        switch target {
        case .add: return "Add instance"
        case .edit(let row): return "Edit instance \(row.number)"
        }
    }

    private var subtitle: String {
        switch target {
        case .add:
            return "Reserve the next instance slot. Choose a name and optional account label and notes — new rows are added to the bottom of the list, then you can drag the handle to reorder. The copy is created when you launch or prepare it."
        case .edit(let row):
            if row.isOfficial {
                return "Instance 1 is the official /Applications/Roblox.app. Only its display details are stored locally."
            }
            return "Update the display details for this generated instance. Changes save immediately to instances-meta.json. Drag the handle in the list to reorder rows."
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Palette.textPrimary)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundColor(Palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("Name")
                DarkTextField(placeholder: "e.g. Main", text: $name)
            }
            .padding(.top, 18)

            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("Account label")
                DarkTextField(placeholder: "e.g. Main account (optional)", text: $account)
            }
            .padding(.top, 13)

            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("Notes (optional)")
                DarkTextField(placeholder: "Anything useful about this instance", text: $notes, axis: .vertical, lineLimit: 2...4)
            }
            .padding(.top, 13)

            if let validationMessage {
                Text(validationMessage)
                    .font(.system(size: 12))
                    .foregroundColor(Palette.red)
                    .padding(.top, 12)
            }

            if let row = editingRow, !row.isOfficial {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundColor(Palette.textFaint)
                    Text("Deleting removes the copy at \(row.appPath), its state record, and its metadata. Official Roblox is never touched.")
                        .font(.system(size: 11))
                        .foregroundColor(Palette.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 14)
            }

            HStack(spacing: 8) {
                if let row = editingRow, !row.isOfficial {
                    Button("Delete…") {
                        showDeleteConfirmation = true
                    }
                    .buttonStyle(DangerButtonStyle())
                    .disabled(model.isBusy)
                }

                Spacer()

                Button("Cancel", action: onClose)
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isBusy)

                Button(isEditing ? "Save" : "Add") {
                    save()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(model.isBusy || trimmedName.isEmpty)
            }
            .padding(.top, 22)
        }
        .padding(22)
        .frame(width: 430)
        .background(Palette.sheet)
        .preferredColorScheme(.dark)
        .onAppear {
            switch target {
            case .add:
                name = ""
                account = ""
                notes = ""
            case .edit(let row):
                name = row.name
                account = row.account
                notes = row.notes
            }
        }
        .alert("Delete instance \(editingRow.map { String($0.number) } ?? "")?", isPresented: $showDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                guard let row = editingRow else { return }
                model.deleteInstance(number: row.number) { success in
                    if success { onClose() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently removes the generated copy (if present), its state record in state.json, and its metadata. Official Roblox is never touched.")
        }
        .alert("NekoRobloxInstances", isPresented: sheetErrorBinding) {
            Button("OK", role: .cancel) { model.dismissError() }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var sheetErrorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { presented in
                if !presented { model.dismissError() }
            }
        )
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(Palette.textSecondary)
    }

    private func save() {
        guard !trimmedName.isEmpty else {
            validationMessage = "Name is required."
            return
        }
        validationMessage = nil

        switch target {
        case .add:
            model.addInstance(name: name, account: account, notes: notes) { success in
                if success { onClose() }
            }
        case .edit(let row):
            model.updateMetadata(
                number: row.number,
                name: name,
                account: account,
                notes: notes,
                order: row.order
            ) { success in
                if success { onClose() }
            }
        }
    }
}
