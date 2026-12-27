import Observation

/// Whether a CarPlay scene is connected. The car's conversation and "Try a Conversation" on the
/// phone would be two voice loops on one audio session, so the trial isn't offered while the
/// car is connected and is ended if the car connects during it.
@MainActor
@Observable
final class CarPlayConnection {
  /// The one the CarPlay scene and the phone's screens share.
  static let shared = CarPlayConnection()

  var connected = false

  /// The phone's trial that is running, if any: the car ends it synchronously as it connects
  /// (`connect()`), before its own voice loop takes the audio session.
  @ObservationIgnored weak var trial: CarTrial?

  /// The car connected: marks it, and ends a running trial at once, before the car's loop is
  /// made. A screen reacting to `connected` is too late: it would end the trial after the car's
  /// loop had begun, and the trial's end would let go of the audio session the car's loop uses.
  func connect() {
    connected = true
    trial?.end()
  }

  init(connected: Bool = false) { self.connected = connected }
}
