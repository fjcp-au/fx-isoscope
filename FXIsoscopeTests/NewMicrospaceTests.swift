import Foundation
import MacroHarness
import MicroProtocol
import Testing

@testable import FXIsoscope

/// New Microspace… (fx-macroharness 1.6.0's `make-microspace`, 1.7.0's `list-folders`): the
/// harness lists a folder's subfolders, each eligible or with its reason, and makes the one
/// chosen a microspace with the address typed. The phone checks only the address's form;
/// the harness's refusals come back as they are.
@MainActor
struct NewMicrospaceTests {
  // MARK: The address form

  @Test func theAddressStartsAsTheHarnessDefault() {
    let draft = NewMicrospaceDraft(
      folder: HarnessFolder(name: "FX-Sketches 2", location: "scopes/FX-Sketches 2", eligible: true))
    #expect(draft.address == HarnessMicrospace.defaultAddress(forFolderNamed: "FX-Sketches 2"))
    #expect(draft.isValid && draft.canCreate)
    #expect(draft.refusal == nil)
  }

  @Test func onlyLettersAndDigitsGo() {
    var draft = NewMicrospaceDraft(
      folder: HarnessFolder(name: "sketches", location: "scopes/sketches", eligible: true))
    draft.address = "  sketch2  "
    #expect(draft.trimmed == "sketch2" && draft.isValid, "trimmed")
    #expect(draft.note == "Letters and digits only, unused in this macrospace.")
    draft.address = "sketch-2"
    #expect(!draft.isValid && !draft.canCreate)
    #expect(draft.note == "Letters and digits only.")
    draft.address = ""
    #expect(!draft.canCreate)
    #expect(draft.note == "Letters and digits only, unused in this macrospace.", "nothing typed")
    draft.address = "sketches"
    draft.isMaking = true
    #expect(!draft.canCreate, "one try at a time")
  }

  @Test func theStartIsItsLocationOrTheRoot() {
    #expect(NewMicrospaceStart(location: nil).id == ".")
    #expect(NewMicrospaceStart(location: "scopes").id == "scopes")
    #expect(HarnessScreen.microspaceRowID("scopes/sketches") == "microspace-row:scopes/sketches")
  }

  // MARK: The connection

  /// A harness online, answering `list-folders` and `make-microspace` as 1.7.0 does.
  private func online(_ fake: FakeHarness) async -> HarnessConnection {
    fake.streams = [
      .init(
        status: 200, lines: [FakeHarness.clientLine(3, resumed: false), FakeHarness.hello],
        stayOpen: true)
    ]
    fake.reply = { body in
      let (req, type, object) = FakeHarness.request(body)
      switch type {
      case "list-folders" where object["location"] as? String == "mixed":
        return .init(
          status: 200,
          lines: [
            #"{"type":"folders","req":"\#(req)","location":"mixed","folders":[{"name":"b","location":"mixed/b","eligible":true},{"name":"Build","location":"mixed/Build","eligible":true},{"name":"a","location":"mixed/a","eligible":true}]}"#
          ])
      case "list-folders" where object["location"] as? String == "nowhere":
        return .init(
          status: 200,
          lines: [#"{"type":"error","req":"\#(req)","message":"there's no folder nowhere"}"#])
      case "list-folders":
        return .init(
          status: 200,
          lines: [
            #"{"type":"folders","req":"\#(req)","location":"scopes","folders":[{"name":"fx-isoscope","location":"scopes/fx-isoscope","eligible":false,"reason":"fx-isoscope is a microspace already"},{"name":"sketches","location":"scopes/sketches","eligible":true}]}"#
          ])
      case "make-microspace" where object["address"] as? String == "arch":
        return .init(
          status: 200,
          lines: [#"{"type":"error","req":"\#(req)","message":"the address arch is taken"}"#])
      case "make-microspace":
        let location = object["location"] as? String ?? ""
        let address = object["address"] as? String ?? "sketches"
        return .init(
          status: 200,
          lines: [
            #"{"type":"microspace-made","req":"\#(req)","location":"\#(location)","address":"\#(address)"}"#
          ])
      default:
        return .init(status: 200, lines: [#"{"type":"sessions","req":"\#(req)","sessions":[]}"#])
      }
    }
    let pairing = Pairing(id: UUID(), baseURL: fake.baseURL, addedAt: .now)
    let harness = HarnessConnection(pairing: pairing, token: "tok", session: fake.session)
    harness.connect()
    #expect(await eventually { harness.status == .online })
    return harness
  }

  private func requests(_ fake: FakeHarness, _ type: String) -> [[String: Any]] {
    fake.seen.map { FakeHarness.request($0.body) }.filter { $0.type == type }.map(\.object)
  }

  @Test func theBrowserListsAFoldersSubfolders() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    let listing = await harness.listFolders(in: "scopes/")
    #expect(
      listing
        == .success([
          HarnessFolder(
            name: "fx-isoscope", location: "scopes/fx-isoscope", eligible: false,
            reason: "fx-isoscope is a microspace already"),
          HarnessFolder(name: "sketches", location: "scopes/sketches", eligible: true),
        ]))
    #expect(requests(fake, "list-folders").first?["location"] as? String == "scopes/")
    #expect(
      await harness.listFolders(in: "nowhere")
        == .failure(HarnessConnection.StartFailure(message: "there's no folder nowhere")))
    harness.suspend()
  }

  @Test func thePickersFoldersAreInTheFindersOrder() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    guard case .success(let folders) = await harness.listFolders(in: "mixed") else {
      Issue.record("no listing")
      return
    }
    #expect(folders.map(\.name) == ["a", "b", "Build"], "the hub's byte order, Build first, is re-sorted")
    harness.suspend()
  }

  @Test func createSendsTheAddressAndARefusalComesBack() async {
    let fake = FakeHarness()
    let harness = await online(fake)
    #expect(
      await harness.makeMicrospace(at: "scopes/sketches", address: "arch")
        == .failure(HarnessConnection.StartFailure(message: "the address arch is taken")))
    #expect(await harness.makeMicrospace(at: "scopes/sketches", address: "sketch2") == .success("sketch2"))
    #expect(await harness.makeMicrospace(at: "scopes/sketches", address: nil) == .success("sketches"))
    let sent = requests(fake, "make-microspace")
    #expect(sent.map { $0["location"] as? String } == ["scopes/sketches", "scopes/sketches", "scopes/sketches"])
    #expect(sent.map { $0["address"] as? String } == ["arch", "sketch2", nil])
    harness.suspend()
  }
}
