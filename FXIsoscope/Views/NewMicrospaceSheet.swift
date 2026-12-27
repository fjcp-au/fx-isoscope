import MacroHarness
import SwiftUI

// New Microspace… on the phone (fx-macroharness 1.6.0's `make-microspace` and 1.7.0's
// `list-folders`; arch's backlog `20261111054116-make-folder-a-microspace`; the Mac's
// since FXMacroscope 1.43.0): a folder of the macrospace becomes a microspace with its
// microbox, so it can run agents and get mail. The phone can't browse the Mac's disk, so
// the harness lists the folders; no New Folder here. The harness checks everything, and
// its refusals show as they are.

/// The address form's state: the folder, the address as typed (the harness's default
/// to begin with), and how the last try went.
struct NewMicrospaceDraft: Equatable {
  let folder: HarnessFolder
  var address: String
  /// The harness's refusal of the last try, shown as it is; nil before one.
  var refusal: String?
  /// A try is with the harness: the form waits.
  var isMaking = false

  init(folder: HarnessFolder) {
    self.folder = folder
    address = HarnessMicrospace.defaultAddress(forFolderNamed: folder.name)
  }

  /// The address as it goes: trimmed.
  var trimmed: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Letters and digits only, at least one (`HarnessMicrospace.isAddress`); whether it's
  /// free, the harness says.
  var isValid: Bool { HarnessMicrospace.isAddress(trimmed) }

  var canCreate: Bool { !isMaking && isValid }

  /// The note under the field: why Create is off, else the rule.
  var note: String {
    if !trimmed.isEmpty && !isValid { return "Letters and digits only." }
    return "Letters and digits only, unused in this macrospace."
  }
}

/// Where New Microspace… starts browsing: a folder's location, or nil for the
/// macrospace's root.
struct NewMicrospaceStart: Identifiable, Equatable {
  let location: String?
  var id: String { location ?? "." }
}

/// The sheet: the folder browser from `start`, then the address form for the folder
/// chosen. `made` is told the new microspace's location once the harness has made it.
struct NewMicrospaceSheet: View {
  let harness: HarnessConnection
  let start: NewMicrospaceStart
  let made: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var path: [Step] = []

  enum Step: Hashable {
    /// Browsing a folder's subfolders.
    case folder(HarnessFolder)
    /// The address form for a folder chosen.
    case address(HarnessFolder)
  }

  var body: some View {
    NavigationStack(path: $path) {
      FolderBrowser(
        harness: harness, location: start.location,
        title: start.location.map { ($0 as NSString).lastPathComponent } ?? harness.name,
        open: { path.append(.folder($0)) }, choose: { path.append(.address($0)) }
      )
      .navigationDestination(for: Step.self) { step in
        switch step {
        case .folder(let folder):
          FolderBrowser(
            harness: harness, location: folder.location, title: folder.name,
            open: { path.append(.folder($0)) }, choose: { path.append(.address($0)) })
        case .address(let folder):
          NewMicrospaceForm(harness: harness, folder: folder) { location in
            made(location)
            dismiss()
          }
        }
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
      }
    }
  }
}

/// One folder's subfolders, as the harness lists them: a tap goes into one (an
/// ineligible folder may hold eligible ones); Choose, on an eligible one, goes on to its
/// address; an ineligible one says why.
struct FolderBrowser: View {
  let harness: HarnessConnection
  let location: String?
  let title: String
  /// Goes into a folder.
  let open: (HarnessFolder) -> Void
  /// Goes on to an eligible folder's address.
  let choose: (HarnessFolder) -> Void
  @State private var listing: Result<[HarnessFolder], HarnessConnection.StartFailure>?

  var body: some View {
    List {
      Section {
        switch listing {
        case nil:
          ProgressView()
            .frame(maxWidth: .infinity)
        case .failure(let failure)?:
          Text(failure.message)
            .foregroundStyle(.red)
            .accessibilityIdentifier("folders-refusal")
        case .success(let folders)? where folders.isEmpty:
          Text("No folders here.")
            .foregroundStyle(.secondary)
        case .success(let folders)?:
          ForEach(folders) { folder in
            row(folder)
          }
        }
      } footer: {
        Text("Choose a folder to make it a microspace, with a mailbox. Tap a folder to look inside it.")
      }
    }
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .task { await load() }
    .refreshable { await load() }
  }

  /// A folder's row: the folder (a tap goes into it) and, when eligible, Choose; two
  /// buttons side by side, not one inside a link, so each takes its own tap.
  private func row(_ folder: HarnessFolder) -> some View {
    HStack(spacing: 10) {
      Button {
        open(folder)
      } label: {
        HStack(spacing: 10) {
          Image(systemName: "folder")
            .foregroundStyle(.secondary)
          VStack(alignment: .leading, spacing: 2) {
            Text(folder.name)
              .foregroundStyle(.primary)
            if let reason = folder.reason {
              Text(reason)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          Spacer(minLength: 8)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel([folder.name, folder.reason].compactMap { $0 }.joined(separator: ", "))
      .accessibilityHint("Shows the folders in it")
      .accessibilityIdentifier("folder-row:" + folder.location)
      if folder.eligible {
        Button("Choose") { choose(folder) }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityLabel("Choose \(folder.name)")
          .accessibilityIdentifier("choose:" + folder.location)
      }
      Image(systemName: "chevron.right")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
    }
  }

  private func load() async {
    listing = await harness.listFolders(in: location)
  }
}

/// The address form: the folder, its mail address (the harness's default, editable),
/// and the harness's refusal as it is, so the address can be changed and tried again.
struct NewMicrospaceForm: View {
  let harness: HarnessConnection
  let made: (String) -> Void
  @State private var draft: NewMicrospaceDraft
  @FocusState private var focused: Bool

  init(harness: HarnessConnection, folder: HarnessFolder, made: @escaping (String) -> Void) {
    self.harness = harness
    self.made = made
    _draft = State(initialValue: NewMicrospaceDraft(folder: folder))
  }

  var body: some View {
    Form {
      Section {
        Text("It gets a .microspace/ and a microbox, so it can run agents and get mail.")
          .foregroundStyle(.secondary)
      } header: {
        Text(draft.folder.location)
          .textCase(nil)
      }
      Section {
        TextField("Address", text: $draft.address)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .keyboardType(.asciiCapable)
          .submitLabel(.done)
          .focused($focused)
          .disabled(draft.isMaking)
          .onSubmit(create)
          .accessibilityIdentifier("microspace-address")
      } header: {
        Text("Mail address")
      } footer: {
        Text(draft.note)
      }
      if let refusal = draft.refusal {
        Section {
          Text(refusal)
            .foregroundStyle(.red)
            .textSelection(.enabled)
            .accessibilityIdentifier("microspace-refusal")
        }
      }
    }
    .navigationTitle("New Microspace: “\(draft.folder.name)”")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        if draft.isMaking {
          ProgressView()
        } else {
          Button("Create", action: create)
            .disabled(!draft.canCreate)
        }
      }
    }
    .onAppear { focused = true }
  }

  private func create() {
    guard draft.canCreate else { return }
    draft.isMaking = true
    draft.refusal = nil
    let location = draft.folder.location
    let address = draft.trimmed
    Task {
      switch await harness.makeMicrospace(at: location, address: address) {
      case .success:
        made(location)
      case .failure(let failure):
        draft.isMaking = false
        draft.refusal = failure.message
      }
    }
  }
}
