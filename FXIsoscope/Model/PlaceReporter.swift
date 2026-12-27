import CoreLocation
import Foundation
import MacroHarness
import MacsSharedCore
import Observation
import UIKit

/// One fix from the phone's location: where, how sure, and when it was taken.
struct PlaceFix: Equatable, Sendable {
  var lat: Double
  var lon: Double
  /// The radius, in metres, the fix is good to.
  var accuracyM: Int
  var at: Date
}

/// What iOS lets the app do with the location.
enum PlaceAuthorization: Equatable, Sendable {
  /// Not asked yet, or the answer isn't in yet.
  case unknown
  case allowed
  /// Don't Allow, Location Services off, or restricted: "Not allowed in Settings".
  case denied
}

/// The names a reverse geocode gave a fix.
struct PlaceNames: Equatable, Sendable {
  var locality: String?
  var region: String?
  var country: String?
  /// The IANA zone of the place found; nil when the geocoder gave none.
  var timeZone: String?
}

/// Where fixes come from: CoreLocation's live updates in the app (`LivePlaceFeed`), a fixed
/// place in the demo, a fake in the tests.
@MainActor
protocol PlaceFeed: AnyObject {
  /// Starts measuring; `fix` and `authorization` are called on the main actor, as they come.
  func start(
    fix: @escaping @MainActor (PlaceFix) -> Void,
    authorization: @escaping @MainActor (PlaceAuthorization) -> Void)
  /// Stops measuring.
  func stop()
  /// The permission as iOS has it now, read at once (nil: not known without asking), so a
  /// permission revoked in iOS Settings is known before a window's `hello` on return.
  func currentAuthorization() -> PlaceAuthorization?
}

extension PlaceFeed {
  func currentAuthorization() -> PlaceAuthorization? { nil }
}

/// Names a fix: MapKit's reverse geocoding in the app (`MapKitPlaceGeocoder`), fixed names in
/// the demo, a fake in the tests. Nil when it fails (offline, at sea).
@MainActor
protocol PlaceGeocoding {
  func names(lat: Double, lon: Double) async -> PlaceNames?
}

/// A window the reporter sends the place to: `HarnessConnection`, or a fake in the tests.
@MainActor
protocol PlaceTarget: AnyObject {
  var placeTargetID: UUID { get }
  /// Its stream is up.
  var placeOnline: Bool { get }
  /// Its `hello` names the `place` feature (`canPlace`).
  var placeOffered: Bool { get }
  /// The place the window's agents are given now (`place-changed`), when it said.
  var agentsPlace: Place? { get }
  func report(place: Place?, device: String, deviceName: String) async -> Result<Void, HarnessCallFailure>
}

/// When the reporter sends and geocodes (fx-agents-arch `2026-11-27-agent-location-design.md`,
/// "FXIsoscope's reporter"): pure, so the tests pin each rule.
enum PlaceRules {
  /// A fix this far, in metres, from the last one sent is sent.
  static let sendMovedMeters: Double = 50
  /// A fix this far, in metres, from the last one geocoded is geocoded again; names found
  /// within it are kept when a geocode fails.
  static let geocodeMovedMeters: Double = 1000
  /// The keep-alive: a window is sent the place at least this often, the fix's time refreshed.
  static let keepAlive: TimeInterval = 5 * 60
  /// How often the keep-alive looks for a window that is due (so none waits much past the five
  /// minutes, whenever it was last sent).
  static let keepAliveTick: TimeInterval = 60
  /// A failed geocode is tried again after this long, or once a fix is a kilometre from it.
  static let geocodeRetry: TimeInterval = 60
  /// A fix older than this is no longer known (maha's hour; the nanoagents' and the car's too).
  static let staleAfter: TimeInterval = 60 * 60

  /// Whether `place` goes to a window that was last sent `last` at `lastAt`.
  static func sends(_ place: Place, last: Place?, lastAt: Date?, now: Date) -> Bool {
    guard let last, let lastAt else { return true }
    return place.movedMeters(from: last) > sendMovedMeters || place.locality != last.locality
      || place.timeZone != last.timeZone || now.timeIntervalSince(lastAt) >= keepAlive
  }

  /// Whether a fix at `lat`, `lon` is geocoded, the last geocode being at `last` in zone
  /// `lastZone` (nil: none yet) and the phone's zone now `zone`.
  static func geocodes(lat: Double, lon: Double, last: Place?, lastZone: String?, zone: String) -> Bool {
    guard let last, let lastZone else { return true }
    return distance(lat: lat, lon: lon, from: last) > geocodeMovedMeters || lastZone != zone
  }

  /// The metres from `place` to `lat`, `lon`.
  static func distance(lat: Double, lon: Double, from place: Place) -> Double {
    var here = place
    here.lat = lat
    here.lon = lon
    return here.movedMeters(from: place)
  }

  /// The fix's time in `zone`, as a place carries it: `2026-11-27T22:41:07+08:00`.
  static func at(_ date: Date, in zone: TimeZone) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = zone
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
  }

  /// The place Settings shows under "Agents see:": "Exampleton, EX · ±12 m · 22:41" (the
  /// coordinates when it has no names).
  static func words(_ place: Place) -> String {
    let names = [place.locality, place.region].compactMap { $0 }.filter { !$0.isEmpty }
    let where_ = names.isEmpty ? String(format: "%.5f, %.5f", place.lat, place.lon) : names.joined(separator: ", ")
    return "\(where_) · ±\(place.accuracyM) m · \(Place.clock(place.at).prefix(5))"
  }
}

/// The phone's place, for the Mac's agents and the phone's own nanoagents (081549): fixes
/// while the app is in the foreground and the switch is on, geocoded now and then, sent to
/// each connected window that takes them. iPhone only: on an iPad there is no feed, so it
/// never asks iOS and has no place.
@MainActor
@Observable
final class PlaceReporter {
  /// Settings › Locator's switch, Share Location with Agents (on by default).
  static let enabledKey = "shareLocationWithAgents"

  /// The one the app and the CarPlay scene share.
  static let shared = PlaceReporter(
    feed: PlaceDevice.isPhone ? LivePlaceFeed() : nil, geocoder: MapKitPlaceGeocoder())

  /// The newest place made from a fix (named, when it was geocoded); nil while there is none,
  /// with the switch off, or after the permission went.
  private(set) var latest: Place?
  /// When `latest`'s fix was taken.
  private(set) var latestFixAt: Date?
  private(set) var authorization: PlaceAuthorization = .unknown
  /// The windows that said `not-the-source`: sent nothing more until the app next opens.
  private(set) var refused: Set<UUID> = []
  /// The windows that said `no-source`: the Mac hasn't chosen its source yet.
  private(set) var noSource: Set<UUID> = []
  /// What each window was last sent and when (taken, or refused with `no-source` or the like,
  /// so the 50 m and 5 minute rules hold for a refusal too).
  private(set) var sent: [UUID: (place: Place, at: Date)] = [:]
  /// The windows that may hold the place, owed `place: null` when it is withdrawn. Kept across
  /// the background (revoking the permission means a trip to iOS Settings), and emptied as each
  /// window takes its null.
  private(set) var owed: Set<UUID> = []
  /// Whether the feed runs (the app is in the foreground and the switch is on).
  private(set) var measuring = false

  var enabled: Bool {
    didSet {
      guard enabled != oldValue else { return }
      defaults?.set(enabled, forKey: Self.enabledKey)
      if enabled {
        if inForeground { startFeed() }
      } else {
        stopFeed()
        withdraw()
      }
    }
  }

  /// Whether this device reports at all (an iPhone: it has a feed).
  var reports: Bool { feed != nil }

  /// Whether the place may go out: the switch on, and the permission not refused.
  var sharing: Bool { enabled && authorization != .denied }

  /// How the nanoagents are told the place went: no longer shared (the switch, or the
  /// permission), or no longer known (an old fix).
  var gone: PlaceGone { sharing ? .stale : .off }

  /// The windows to send to; `AppState` sets it.
  @ObservationIgnored var targets: () -> [any PlaceTarget] = { [] }
  @ObservationIgnored var now: () -> Date = Date.init
  @ObservationIgnored var zone: () -> TimeZone = { .current }
  @ObservationIgnored let device: String
  @ObservationIgnored let deviceName: String
  @ObservationIgnored private let feed: (any PlaceFeed)?
  @ObservationIgnored private let geocoder: any PlaceGeocoding
  /// Where the switch is kept; nil keeps it in memory (the demo, the tests).
  @ObservationIgnored private let defaults: UserDefaults?
  /// The last geocode: where, its names and the phone's zone then.
  @ObservationIgnored private var geocoded: (place: Place, names: PlaceNames, zone: String)?
  /// The last geocode that failed, where and when: not tried again within the minute and the
  /// kilometre.
  @ObservationIgnored private var geocodeFailed: (place: Place, at: Date)?
  @ObservationIgnored private var geocoding = false
  /// The time of the newest fix taken (the keep-alive refreshes `latestFixAt`, not this): an
  /// older fix, from a slow geocode, is dropped.
  @ObservationIgnored private var newestFix: Date?
  @ObservationIgnored private var inForeground = false
  @ObservationIgnored private var keepAliveTask: Task<Void, Never>?
  /// The windows a report is out to: each window's reports go one at a time, in order.
  @ObservationIgnored private var sending: Set<UUID> = []
  /// The next report for each window, sent when the one out to it is answered; a newer one
  /// replaces it (a withdrawal replaces a place).
  @ObservationIgnored private var queued: [UUID: Queued] = [:]

  private struct Queued {
    let place: Place?
    let target: any PlaceTarget
  }

  init(
    feed: (any PlaceFeed)?, geocoder: any PlaceGeocoding, defaults: UserDefaults? = .standard,
    device: String = PlaceDevice.identifier, deviceName: String = PlaceDevice.modelName
  ) {
    self.feed = feed
    self.geocoder = geocoder
    self.defaults = defaults
    self.device = device
    self.deviceName = deviceName
    enabled = defaults?.object(forKey: Self.enabledKey) as? Bool ?? true
  }

  // MARK: The app's life

  /// The app came to the foreground: a window that refused is asked again, and the feed starts.
  func foreground() {
    inForeground = true
    refused = []
    if let now = feed?.currentAuthorization() { authorized(now) }
    if enabled { startFeed() }
  }

  /// The app went to the background: it stops measuring and sends nothing more (maha's hour
  /// takes over); a window is sent the place afresh when it next connects.
  func background() {
    inForeground = false
    stopFeed()
    sent = [:]
  }

  /// A window's stream opened and it said `hello`: sent the place at once, or the withdrawal it
  /// is owed (the switch went off, or the permission, while it was away).
  func connected(_ target: any PlaceTarget) {
    let id = target.placeTargetID
    sent[id] = nil
    if let place = fresh() {
      send(place, to: target)
    } else if !sharing, owed.contains(id) {
      send(nil, to: target)
    }
  }

  /// The place the nanoagents and the car are given: the latest, while the switch is on and
  /// its fix is under an hour old.
  func current() -> Place? { fresh() }

  // MARK: Fixes

  /// A fix came: named (geocoded when it moved far or the zone changed), kept, and sent to
  /// each window that needs it.
  func received(_ fix: PlaceFix) async {
    guard sharing, reports, inForeground, !isOlder(fix) else { return }
    let phoneZone = zone()
    let zoneNow = phoneZone.identifier
    var place = Place(
      lat: fix.lat, lon: fix.lon, accuracyM: max(0, fix.accuracyM), timeZone: zoneNow,
      at: PlaceRules.at(fix.at, in: phoneZone), sourceName: deviceName)
    var names: PlaceNames?
    if !geocoding, !retryWaits(fix),
      PlaceRules.geocodes(
        lat: fix.lat, lon: fix.lon, last: geocoded?.place, lastZone: geocoded?.zone, zone: zoneNow)
    {
      geocoding = true
      let found = await geocoder.names(lat: fix.lat, lon: fix.lon)
      geocoding = false
      if let found {
        geocoded = (place, found, zoneNow)
        geocodeFailed = nil
        names = found
      } else {
        geocodeFailed = (place, now())
      }
    }
    // A failed geocode (or one skipped) keeps the last names within the kilometre; further
    // away the place has the coordinates and the phone's zone alone.
    if names == nil, let geocoded,
      PlaceRules.distance(lat: fix.lat, lon: fix.lon, from: geocoded.place) <= PlaceRules.geocodeMovedMeters
    {
      names = geocoded.names
    }
    if let names {
      place.locality = names.locality
      place.region = names.region
      place.country = names.country
      if let named = names.timeZone, let namedZone = TimeZone(identifier: named) {
        place.timeZone = named
        place.at = PlaceRules.at(fix.at, in: namedZone)
      }
    }
    // While it geocoded the switch may have gone off, or the permission, the app may have gone
    // to the background, or a newer fix may have come.
    guard sharing, inForeground, !isOlder(fix) else { return }
    latest = place
    latestFixAt = fix.at
    newestFix = fix.at
    sendAll()
  }

  private func isOlder(_ fix: PlaceFix) -> Bool {
    guard let newestFix else { return false }
    return fix.at < newestFix
  }

  /// A geocode failed within the last minute and the kilometre: not tried again yet.
  private func retryWaits(_ fix: PlaceFix) -> Bool {
    guard let geocodeFailed else { return false }
    return now().timeIntervalSince(geocodeFailed.at) < PlaceRules.geocodeRetry
      && PlaceRules.distance(lat: fix.lat, lon: fix.lon, from: geocodeFailed.place) <= PlaceRules.geocodeMovedMeters
  }

  /// The feed's word on the permission: withdrawn, the place goes with it.
  func authorized(_ authorization: PlaceAuthorization) {
    let was = self.authorization
    self.authorization = authorization
    if authorization == .denied, was != .denied { withdraw() }
  }

  /// The keep-alive's tick: the latest place, with its time refreshed, to each window due
  /// (`PlaceRules.sends`: five minutes since it was last sent).
  func keepAlive() {
    // A withdrawal that failed (a dropped request) is tried again each tick while it is owed.
    if !sharing {
      for target in targets() where owed.contains(target.placeTargetID) { send(nil, to: target) }
      return
    }
    guard inForeground, var place = latest, let placeZone = TimeZone(identifier: place.timeZone)
    else { return }
    let moment = now()
    place.at = PlaceRules.at(moment, in: placeZone)
    latest = place
    latestFixAt = moment
    sendAll()
  }

  // MARK: Sending

  private func fresh() -> Place? {
    guard sharing, let latest, let latestFixAt,
      now().timeIntervalSince(latestFixAt) < PlaceRules.staleAfter
    else { return nil }
    return latest
  }

  private func sendAll() {
    guard sharing, let place = latest else { return }
    for target in targets() {
      let last = sent[target.placeTargetID]
      if PlaceRules.sends(place, last: last?.place, lastAt: last?.at, now: now()) {
        send(place, to: target)
      }
    }
  }

  /// Queues a report to the window; the window's reports go one at a time, so a withdrawal
  /// always lands after a place still in flight.
  private func send(_ place: Place?, to target: any PlaceTarget) {
    let id = target.placeTargetID
    guard target.placeOnline, target.placeOffered, place == nil || !refused.contains(id) else { return }
    if place != nil { owed.insert(id) }
    queued[id] = Queued(place: place, target: target)
    guard !sending.contains(id) else { return }
    sending.insert(id)
    Task { await drain(id) }
  }

  /// Sends the window's queued reports in turn, until none is left.
  private func drain(_ id: UUID) async {
    while let next = queued.removeValue(forKey: id) {
      let at = now()
      let result = await next.target.report(place: next.place, device: device, deviceName: deviceName)
      switch (result, next.place) {
      case (.success, let place?):
        noSource.remove(id)
        sent[id] = (place, at)
      case (.success, nil):
        sent[id] = nil
        owed.remove(id)
      case (.failure(let failure), let place):
        switch failure.reason {
        case "not-the-source":
          // The window takes no place from this device, so it holds none of it.
          refused.insert(id)
          sent[id] = nil
          owed.remove(id)
        case "no-source":
          noSource.insert(id)
          owed.remove(id)
          if let place { sent[id] = (place, at) }
        default:
          // Counted as sent, so a refusal isn't repeated on every fix; a null stays owed.
          if let place { sent[id] = (place, at) }
        }
      }
    }
    sending.remove(id)
  }

  /// The switch went off, or the permission: `place: null` to each window that may hold the
  /// place (one away now is sent it when it next connects).
  private func withdraw() {
    latest = nil
    latestFixAt = nil
    newestFix = nil
    for target in targets() where owed.contains(target.placeTargetID) {
      send(nil, to: target)
    }
    sent = [:]
  }

  private func startFeed() {
    guard let feed, !measuring else { return }
    measuring = true
    feed.start(
      fix: { [weak self] fix in Task { await self?.received(fix) } },
      authorization: { [weak self] in self?.authorized($0) })
    keepAliveTask?.cancel()
    keepAliveTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(PlaceRules.keepAliveTick))
        guard !Task.isCancelled, let self else { return }
        self.keepAlive()
      }
    }
  }

  private func stopFeed() {
    guard measuring else { return }
    measuring = false
    feed?.stop()
    keepAliveTask?.cancel()
    keepAliveTask = nil
  }

  // MARK: Settings

  /// What Settings › Locator says the agents see.
  enum AgentsSee: Equatable {
    case place(Place)
    /// The switch is off.
    case off
    case notAllowed
    case notConnected
    case notTheSource
    case needsNewerMac
    /// The Mac answered `no-source`: it hasn't chosen its location source yet.
    case noSourceYet
    /// Connected and allowed, with no place taken yet.
    case waiting
  }

  /// The "Agents see:" line's state, over the windows now.
  func agentsSee() -> AgentsSee {
    guard enabled else { return .off }
    if authorization == .denied { return .notAllowed }
    let online = targets().filter(\.placeOnline)
    guard !online.isEmpty else { return .notConnected }
    let taking = online.filter(\.placeOffered)
    guard !taking.isEmpty else { return .needsNewerMac }
    let sources = taking.filter { !refused.contains($0.placeTargetID) }
    guard !sources.isEmpty else { return .notTheSource }
    for target in sources {
      if let given = target.agentsPlace { return .place(given) }
      if !noSource.contains(target.placeTargetID), let taken = sent[target.placeTargetID] {
        return .place(taken.place)
      }
    }
    return sources.allSatisfy { noSource.contains($0.placeTargetID) } ? .noSourceYet : .waiting
  }
}

/// CoreLocation's live updates (`CLLocationUpdate.liveUpdates`), When In Use, under a
/// service session while it runs; full accuracy when Precise is on.
@MainActor
final class LivePlaceFeed: PlaceFeed {
  private var task: Task<Void, Never>?
  private var session: CLServiceSession?

  func currentAuthorization() -> PlaceAuthorization? {
    switch CLLocationManager().authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways: .allowed
    case .denied, .restricted: .denied
    case .notDetermined: .unknown
    @unknown default: nil
    }
  }

  func start(
    fix: @escaping @MainActor (PlaceFix) -> Void,
    authorization: @escaping @MainActor (PlaceAuthorization) -> Void
  ) {
    guard task == nil else { return }
    session = CLServiceSession(authorization: .whenInUse)
    task = Task { @MainActor in
      do {
        for try await update in CLLocationUpdate.liveUpdates() {
          if Task.isCancelled { return }
          if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted {
            authorization(.denied)
            continue
          }
          guard let location = update.location else { continue }
          authorization(.allowed)
          fix(
            PlaceFix(
              lat: location.coordinate.latitude, lon: location.coordinate.longitude,
              accuracyM: Int(location.horizontalAccuracy.rounded()), at: location.timestamp))
        }
      } catch {
        // The updates ended; the next foreground starts them again.
      }
    }
  }

  func stop() {
    task?.cancel()
    task = nil
    session?.invalidate()
    session = nil
  }
}

/// The device the reports name: its `identifierForVendor` and its model, never the name the
/// human gave it.
@MainActor
enum PlaceDevice {
  static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

  static var identifier: String { UIDevice.current.identifierForVendor?.uuidString ?? "unknown" }

  /// The model's name ("iPhone 17 Pro") from its hardware identifier; "iPhone" for one this
  /// build doesn't know.
  static var modelName: String {
    var machine = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
    if machine == nil {
      var info = utsname()
      uname(&info)
      machine = withUnsafeBytes(of: &info.machine) { raw in
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
      }
    }
    return machine.flatMap { models[$0] } ?? "iPhone"
  }

  static let models: [String: String] = [
    "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
    "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max", "iPhone17,3": "iPhone 16",
    "iPhone17,4": "iPhone 16 Plus", "iPhone17,5": "iPhone 16e",
    "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,3": "iPhone 17",
    "iPhone18,4": "iPhone Air",
  ]
}
