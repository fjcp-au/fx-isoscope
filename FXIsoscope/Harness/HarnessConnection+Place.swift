import Foundation
import MacroHarness
import MacsSharedCore

/// A window as somewhere the phone's place goes (`PlaceReporter`): its stream up, and its
/// `hello` naming `place`.
extension HarnessConnection: PlaceTarget {
  var placeTargetID: UUID { id }
  var placeOnline: Bool { status == .online }
  var placeOffered: Bool { client.canPlace }

  func report(place: Place?, device: String, deviceName: String) async -> Result<Void, HarnessCallFailure> {
    let client = client
    return await client.place(device: device, deviceName: deviceName, place: place)
  }
}
