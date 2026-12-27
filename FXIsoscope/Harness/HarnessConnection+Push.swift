import Foundation
import MacroHarness

/// What a harness is told about this phone's notifications: its token, which APNs it's
/// for, and whether to push to it (the system allows notifications, and they aren't off
/// for this harness); `push-register` if so, `push-unregister` if not.
struct PushRegistration: Equatable, Sendable {
  var token: String
  var environment: PushEnvironment
  var wanted: Bool

  /// The optional pushes this app takes (scki 6.32.0): the quiet end alert, which the app
  /// never shows in front and tidies away (`PushCenter.presentation`, `PushTidy`).
  static let features = [HarnessPushFeature.endedAlert]

  /// Tells `client`'s harness so (`pushRegister` or `pushUnregister`).
  func tell(_ client: HarnessClient) async -> Result<Void, HarnessCallFailure> {
    if wanted {
      return await client.pushRegister(
        token: token, environment: environment.rawValue, features: Self.features)
    }
    return await client.pushUnregister(token: token)
  }
}

/// Phone notifications, the harness's side of them (fx-macroharness 1.2.0): registering
/// this phone's token each time the stream opens, and `focus`, the session on screen.
/// Sent with `HarnessClient`'s typed calls (`pushRegister`, `pushUnregister`, `focus`); a
/// harness that doesn't know them refuses, and nothing comes of it.
extension HarnessConnection {
  /// A new token, or notifications turned on or off: sent now if online, and each time
  /// the stream opens from now on.
  func setPush(_ registration: PushRegistration?) {
    guard registration != push else { return }
    push = registration
    guard status.isOnline, let registration else { return }
    send { _ = await registration.tell($0) }
  }

  /// The harness is forgotten: it pushes to this phone no more. Waits for the answer, so
  /// it goes before `leave`; the stream may be down already, but the client id stands.
  func unregisterPush() async {
    guard let push else { return }
    await pushChain?.value
    _ = await client.pushUnregister(token: push.token)
  }

  /// A session's screen opened, with the app in front: it's in this phone's focus, so the
  /// harness pushes nothing for it.
  func focus(on session: HarnessSessionID) {
    guard focusWanted != session else { return }
    focusWanted = session
    sendFocus()
  }

  /// A session's screen closed: no session is in focus, unless another screen has taken
  /// it already.
  func unfocus(_ session: HarnessSessionID) {
    guard focusWanted == session else { return }
    focusWanted = nil
    sendFocus()
  }

  /// The stream (re)opened: the harness has no focus for this client, and may not have
  /// its token.
  func pushStreamOpened() {
    if let push { send { _ = await push.tell($0) } }
    if focusWanted != nil { sendFocus() }
  }

  /// The app left the front (background, inactive, phone locked): the harness is told no
  /// session is in focus, so a stale claim never silences a push (item 115258). The screen's
  /// own claim (`focusWanted`) stays, and goes again as the stream reopens. Call before the
  /// stream drops: a suspended harness can't send.
  func clearFocusForSuspend() {
    guard focusWanted != nil, status.isOnline else { return }
    send { _ = await $0.focus(session: nil) }
    log("focus cleared: app not in front")
  }

  /// Done when the requests sent so far have been answered.
  func pushSettled() async {
    await pushChain?.value
  }

  private func sendFocus() {
    guard status.isOnline else { return }  // the stream's opening sends it
    let session = focusWanted
    send { _ = await $0.focus(session: session) }
  }

  /// Sends after the requests before it have been answered.
  private func send(_ call: @escaping @Sendable (HarnessClient) async -> Void) {
    let previous = pushChain
    let client = client
    pushChain = Task {
      await previous?.value
      await call(client)
    }
  }
}
