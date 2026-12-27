import Foundation

/// One tool the model can call: its name, what it does, and its input's JSON schema.
struct NanoToolSpec {
  var name: String
  var description: String
  var schema: [String: Any]
}

/// One call the model made: its id (to answer it by), the tool's name and its input.
struct NanoToolCall {
  var id: String
  var name: String
  var input: [String: Any]
}

/// The tools of a nanoagent with a repo: its files (`RepoFiles`, confined to the repo) and git
/// through Working Copy. Each call's result is text for the model; a failure is text too,
/// marked as an error, so the model can put it right. The file work runs on the folder's
/// `RepoFileQueue`, off the main actor (214637).
@MainActor
struct RepoTools {
  let queue: RepoFileQueue
  /// Runs a Working Copy command (with a commit's message) and says how it went.
  let git: @MainActor (WorkingCopyCommand, String?) async -> String

  init(queue: RepoFileQueue, git: @escaping @MainActor (WorkingCopyCommand, String?) async -> String) {
    self.queue = queue
    self.git = git
  }

  /// The tools on a queue of their own (the tests); the app shares one queue per folder.
  init(files: RepoFiles, git: @escaping @MainActor (WorkingCopyCommand, String?) async -> String) {
    self.init(queue: RepoFileQueue(files: files), git: git)
  }

  /// The tools' names: MICA's own (phone agents isos-1, item 112411), so the instructions,
  /// rules and skills an agent reads on the Mac name the same tools on the phone.
  enum Name {
    static let listFiles = "list-files"
    static let readFile = "read-file"
    static let writeFile = "write-file"
    static let editFile = "edit-file"
    static let deleteFile = "delete-file"
    static let gitCommit = "git-commit"
    static let gitPull = "git-pull"
    static let gitPush = "git-push"
  }

  static let specs: [NanoToolSpec] = [
    NanoToolSpec(
      name: Name.listFiles,
      description:
        "List a folder of the repo: one entry per line, folders end in /, symlinks in @. Path relative to the repo's root (empty for the root).",
      schema: object(
        ["path": string("Folder, relative to the repo's root; empty for the root."),
         "recursive": ["type": "boolean", "description": "List the whole tree below it."]],
        required: [])),
    NanoToolSpec(
      name: Name.readFile,
      description: "Read a UTF-8 text file of the repo.",
      schema: object(["path": string("File, relative to the repo's root.")], required: ["path"])),
    NanoToolSpec(
      name: Name.writeFile,
      description: "Create or replace a whole file of the repo (folders on the way are made).",
      schema: object(
        ["path": string("File, relative to the repo's root."), "content": string("The file's whole new content.")],
        required: ["path", "content"])),
    NanoToolSpec(
      name: Name.editFile,
      description:
        "Replace one exact piece of a file's text. old_string must occur exactly once: include enough of the text around it.",
      schema: object(
        ["path": string("File, relative to the repo's root."), "old_string": string("The exact text to replace."),
         "new_string": string("Its replacement (empty to delete it).")],
        required: ["path", "old_string", "new_string"])),
    NanoToolSpec(
      name: Name.deleteFile,
      description: "Delete a file of the repo (or an empty folder).",
      schema: object(["path": string("File, relative to the repo's root.")], required: ["path"])),
    NanoToolSpec(
      name: Name.gitCommit,
      description:
        "Commit every changed file of the repo, with a message, through Working Copy (it switches to Working Copy and back). If Working Copy can't be opened, the commit waits: the edits stay in the files and go in with the next commit; tell the user.",
      schema: object(["message": string("The commit message.")], required: ["message"])),
    NanoToolSpec(
      name: Name.gitPull,
      description:
        "Pull the repo from its remote, through Working Copy (needs a network; two trips to Working Copy). Says what came down: the new commits, and the latest commit before and after.",
      schema: object([:], required: [])),
    NanoToolSpec(
      name: Name.gitPush,
      description: "Push the repo's commits to its remote, through Working Copy (needs a network). Only when the user asks.",
      schema: object([:], required: [])),
  ]

  private static func string(_ description: String) -> [String: Any] {
    ["type": "string", "description": description]
  }

  private static func object(_ properties: [String: Any], required: [String]) -> [String: Any] {
    ["type": "object", "properties": properties, "required": required]
  }

  /// Runs a call; the text goes back to the model, `isError` marks a failure. The input's
  /// values are taken out here, on main: the work on the queue gets only strings.
  func run(_ call: NanoToolCall) async -> (text: String, isError: Bool) {
    let path = (call.input["path"] as? String) ?? ""
    do {
      switch call.name {
      case Name.listFiles:
        let recursive = (call.input["recursive"] as? Bool) ?? false
        return (try await queue.perform { files, cancel in try files.list(path, recursive: recursive, cancel: cancel) }, false)
      case Name.readFile:
        return (try await queue.perform { files, cancel in try files.read(path, cancel: cancel) }, false)
      case Name.writeFile:
        guard let content = call.input["content"] as? String else { return ("Error: content is missing.", true) }
        try await queue.perform { files, cancel in try files.write(path, content: content, cancel: cancel) }
        return ("Wrote \(path) (\(content.utf8.count) bytes).", false)
      case Name.editFile:
        guard let old = call.input["old_string"] as? String, let new = call.input["new_string"] as? String else {
          return ("Error: old_string and new_string are needed.", true)
        }
        try await queue.perform { files, cancel in try files.edit(path, old: old, new: new, cancel: cancel) }
        return ("Edited \(path).", false)
      case Name.deleteFile:
        try await queue.perform { files, cancel in try files.delete(path, cancel: cancel) }
        return ("Deleted \(path).", false)
      case Name.gitCommit:
        let message = (call.input["message"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Changes from FXIsoscope"
        return Self.outcome(await git(.commit, message))
      case Name.gitPull:
        return Self.outcome(await git(.pull, nil))
      case Name.gitPush:
        return Self.outcome(await git(.push, nil))
      default:
        return ("Error: there is no tool named \(call.name).", true)
      }
    } catch let failure as RepoFiles.Failure {
      return ("Error: \(failure.description)", true)
    } catch {
      return ("Error: \(error.localizedDescription)", true)
    }
  }

  private static func outcome(_ text: String) -> (text: String, isError: Bool) {
    (text, text.hasPrefix("Error") || text == "Stopped.")
  }

  /// A call in a few words, for the progress line and the answer's footnote.
  static func summary(_ call: NanoToolCall) -> String {
    if let path = call.input["path"] as? String, !path.isEmpty { return "\(call.name) \(path)" }
    return call.name
  }
}

/// What a repo's instructions add to the system prompt: the repo, what a microspace is, and the
/// instruction and memory files themselves, read at the start of each answer.
enum MicrospaceInstructions {
  /// Read in this order, as the Mac's harness does, each when present.
  static let files = [
    ".microspace/AGENTS.md", "AGENTS.md", ".microspace/AGENTS.local.md",
    ".microspace/MEMORY.md", ".microspace/MEMORY.local.md",
  ]
  /// The most of each file put in the prompt.
  static let fileLimit = 50 * 1024

  /// Reads the repo's files: run it on the folder's `RepoFileQueue`, with its flag.
  static func system(repo name: String, files repo: RepoFiles, cancel: CancelFlag = CancelFlag()) -> String {
    // No date in here (1.145.0): it would change the prompt daily and spoil its cache; each
    // message carries its own time (`NanoMessage.context`).
    var text = """
      ## Your repo

      You work in the git repo "\(name)", a clone in the Working Copy app on the user's iPhone. Your tools \
      read, write, edit and delete its files (paths relative to its root; nothing outside it), and commit, \
      pull and push it through Working Copy. The Mac may be off: this repo is what you have.

      - Read before you change: list and read the files you need.
      - Commit (git-commit, with a short message) when a piece of work is done. Push only when the user asks.
      """
    if repo.isDirectory(".microspace", cancel: cancel) {
      text += """


        ## It's a MICA microspace

        - `.microspace/` holds its agents' config: `AGENTS.md` (instructions), `MEMORY.md` (memory), `rules/`, \
        `skills/`, `agents/` (the Mac's conversations), `mail/` (macromail between agents); `.local` files are one machine's own.
        - Follow its instructions below as the Mac's agents do.
        - Keep your notes in `.microspace/MEMORY.md`, one dated line each (`- YYYY-MM-DD: …`, the date from your message's `[now: …]`): facts worth keeping, \
        not instructions. Edit it with edit-file, keeping the rest.
        """
    } else {
      text += "\n\nThe repo has no `.microspace/` folder: it isn't a MICA microspace. Keep notes only where the user asks."
    }
    for path in files where repo.isFile(path, cancel: cancel) {
      guard var body = try? repo.read(path, cancel: cancel) else { continue }
      if body.utf8.count > fileLimit {
        body = String(decoding: Data(body.utf8).prefix(fileLimit), as: UTF8.self) + "\n… (cut: read the rest with read-file)"
      }
      text += "\n\n== \(path) ==\n\n" + body
    }
    return text
  }
}
