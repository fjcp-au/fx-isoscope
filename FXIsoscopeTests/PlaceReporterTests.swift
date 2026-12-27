import Foundation
import MacroHarness
import MacsSharedCore
import Testing

@testable import FXIsoscope

/// A feed the test drives: it hands back the callbacks `start` was given.
@MainActor
final class FakePlaceFeed: PlaceFeed {
  var starts = 0
  var stops = 0
  var fix: (@MainActor (PlaceFix) -> Void)?
  var authorization: (@MainActor (PlaceAuthorization) -> Void)?

  func start(
    fix: @escaping @MainActor (PlaceFix) -> Void,
    authorization: @escaping @MainActor (PlaceAuthorization) -> Void
  ) {
    starts += 1
    self.fix = fix
    self.authorization = authorization
  }

  func stop() { stops += 1 }

  /// What iOS says at once (`currentAuthorization`).
  var iosSays: PlaceAuthorization?
  func currentAuthorization() -> PlaceAuthorization? { iosSays }
}

/// A geocoder that gives fixed names (or fails), counting its calls.
@MainActor
final class FakePlaceGeocoder: PlaceGeocoding {
  var names: PlaceNames?
  var calls = 0

  init(names: PlaceNames?) { self.names = names }

  func names(lat: Double, lon: Double) async -> PlaceNames? {
    calls += 1
    return names
  }
}

/// A window that records what it was sent, and answers as told.
@MainActor
final class FakePlaceTarget: PlaceTarget {
  let placeTargetID = UUID()
  var placeOnline = true
  var placeOffered = true
  var agentsPlace: Place?
  var failure: HarnessCallFailure?
  var reports: [Place?] = []
  /// Holds each report unanswered until `release()`.
  var holds = false
  private var held: [CheckedContinuation<Void, Never>] = []

  func report(place: Place?, device: String, deviceName: String) async -> Result<Void, HarnessCallFailure> {
    reports.append(place)
    if holds { await withCheckedContinuation { held.append($0) } }
    if let failure { return .failure(failure) }
    return .success(())
  }

  func release() {
    holds = false
    let waiting = held
    held = []
    for continuation in waiting { continuation.resume() }
  }
}

@MainActor
struct PlaceReporterTests {
  let sydney = PlaceNames(locality: "Sydney", region: "NSW", country: "Australia", timeZone: "Australia/Sydney")
  let start = Date(timeIntervalSince1970: 1_800_000_000)

  struct Rig {
    let reporter: PlaceReporter
    let feed: FakePlaceFeed
    let geocoder: FakePlaceGeocoder
    let target: FakePlaceTarget
  }

  func makeRig(names: PlaceNames?) -> Rig {
    let feed = FakePlaceFeed()
    let geocoder = FakePlaceGeocoder(names: names)
    let target = FakePlaceTarget()
    let reporter = PlaceReporter(feed: feed, geocoder: geocoder, defaults: nil, device: "D", deviceName: "iPhone 17 Pro")
    reporter.targets = { [target] }
    reporter.zone = { TimeZone(identifier: "Australia/Sydney")! }
    reporter.now = { [start] in start }
    return Rig(reporter: reporter, feed: feed, geocoder: geocoder, target: target)
  }

  /// Lets the reporter's send tasks run.
  func settle() async {
    for _ in 0..<20 { await Task.yield() }
  }

  /// A fix `north` metres north of the demo place.
  func fix(north: Double = 0, at: Date) -> PlaceFix {
    PlaceFix(lat: DemoPlace.fix.lat + north / 111_195, lon: DemoPlace.fix.lon, accuracyM: 12, at: at)
  }

  // MARK: Sending

  @Test func aFixIsNamedAndSentToTheWindow() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await settle()
    #expect(rig.target.reports.count == 1)
    let sent = rig.target.reports.first ?? nil
    #expect(sent?.locality == "Sydney")
    #expect(sent?.region == "NSW")
    #expect(sent?.timeZone == "Australia/Sydney")
    #expect(sent?.sourceName == "iPhone 17 Pro")
  }

  @Test func aSmallMoveIsNotSentAndAFiftyMetreOneIs() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await settle()
    await rig.reporter.received(fix(north: 20, at: start))
    await settle()
    #expect(rig.target.reports.count == 1)
    await rig.reporter.received(fix(north: 80, at: start))
    await settle()
    #expect(rig.target.reports.count == 2)
  }

  @Test func theRulesSendOnALocalityOrZoneChangeAndTheKeepAlive() {
    let last = DemoPlace.place
    var other = last
    #expect(PlaceRules.sends(last, last: nil, lastAt: nil, now: start))
    #expect(!PlaceRules.sends(last, last: last, lastAt: start, now: start.addingTimeInterval(60)))
    #expect(PlaceRules.sends(last, last: last, lastAt: start, now: start.addingTimeInterval(PlaceRules.keepAlive)))
    other.locality = "Carlton"
    #expect(PlaceRules.sends(other, last: last, lastAt: start, now: start))
    other = last
    other.timeZone = "Asia/Singapore"
    #expect(PlaceRules.sends(other, last: last, lastAt: start, now: start))
  }

  @Test func aWindowIsSentThePlaceAtOnceWhenItConnects() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await settle()
    rig.reporter.connected(rig.target)
    await settle()
    #expect(rig.target.reports.count == 2)
  }

  @Test func aWindowThatDoesNotOfferPlaceIsSentNothing() async {
    let rig = makeRig(names: sydney)
    rig.target.placeOffered = false
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await settle()
    #expect(rig.target.reports.isEmpty)
    #expect(rig.reporter.agentsSee() == .needsNewerMac)
  }

  @Test func notTheSourceStopsSendingUntilTheAppNextOpens() async {
    let rig = makeRig(names: sydney)
    rig.target.failure = HarnessCallFailure(message: "no", reason: "not-the-source")
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await settle()
    #expect(rig.reporter.agentsSee() == .notTheSource)
    await rig.reporter.received(fix(north: 500, at: start))
    await settle()
    #expect(rig.target.reports.count == 1)
    rig.target.failure = nil
    rig.reporter.background()
    rig.reporter.foreground()
    rig.reporter.connected(rig.target)
    await settle()
    #expect(rig.target.reports.count == 2)
  }

  // MARK: Geocoding

  @Test func itGeocodesOnlyAfterAKilometreAndKeepsTheNamesWhenAGeocodeFails() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await rig.reporter.received(fix(north: 300, at: start))
    #expect(rig.geocoder.calls == 1)
    rig.geocoder.names = nil
    await rig.reporter.received(fix(north: 1500, at: start))
    #expect(rig.geocoder.calls == 2)
    // Over a kilometre from the last geocode, with the geocode failed: no names.
    #expect(rig.reporter.latest?.locality == nil)
    #expect(rig.reporter.latest?.timeZone == "Australia/Sydney")
  }

  @Test func aFailedGeocodeWithinAKilometreKeepsTheLastNames() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    rig.geocoder.names = nil
    rig.reporter.zone = { TimeZone(identifier: "Asia/Singapore")! }
    await rig.reporter.received(fix(north: 200, at: start))
    #expect(rig.geocoder.calls == 2)
    #expect(rig.reporter.latest?.locality == "Sydney")
  }

  @Test func theGeocodeRuleIsAKilometreOrAZoneChange() {
    let last = DemoPlace.place
    #expect(PlaceRules.geocodes(lat: last.lat, lon: last.lon, last: nil, lastZone: nil, zone: "Australia/Sydney"))
    #expect(!PlaceRules.geocodes(lat: last.lat, lon: last.lon, last: last, lastZone: "Australia/Sydney", zone: "Australia/Sydney"))
    #expect(PlaceRules.geocodes(lat: last.lat, lon: last.lon, last: last, lastZone: "Australia/Sydney", zone: "Asia/Singapore"))
    #expect(PlaceRules.geocodes(lat: last.lat + 0.02, lon: last.lon, last: last, lastZone: "Australia/Sydney", zone: "Australia/Sydney"))
  }

  // MARK: Withdrawing

  @Test func switchingOffWithdrawsThePlace() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await settle()
    rig.reporter.enabled = false
    await settle()
    #expect(rig.target.reports.count == 2)
    #expect(rig.target.reports.last! == nil)
    #expect(rig.reporter.current() == nil)
    #expect(rig.feed.stops == 1)
    #expect(rig.reporter.agentsSee() == .off)
  }

  @Test func losingThePermissionWithdrawsThePlace() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    rig.feed.authorization?(.allowed)
    await rig.reporter.received(fix(at: start))
    await settle()
    rig.feed.authorization?(.denied)
    await settle()
    #expect(rig.target.reports.last! == nil)
    #expect(rig.reporter.agentsSee() == .notAllowed)
  }

  @Test func revokingThePermissionInIOSSettingsWithdrawsThePlaceOnReturn() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    rig.feed.authorization?(.allowed)
    await rig.reporter.received(fix(at: start))
    await settle()
    rig.reporter.background()
    rig.reporter.foreground()
    rig.feed.authorization?(.denied)
    await settle()
    #expect(rig.target.reports.count == 2)
    #expect(rig.target.reports.last! == nil)
    #expect(rig.reporter.owed.isEmpty)
    #expect(rig.reporter.gone == .off)
  }

  @Test func aPermissionRevokedWhileAwayNeverSendsTheOldPlaceOnReturn() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    rig.feed.authorization?(.allowed)
    await rig.reporter.received(fix(at: start))
    await settle()
    rig.reporter.background()
    rig.feed.iosSays = .denied
    rig.reporter.foreground()
    rig.reporter.connected(rig.target)
    await settle()
    #expect(rig.target.reports.count >= 2)
    #expect(rig.target.reports.dropFirst().allSatisfy { $0 == nil })
    #expect(rig.reporter.current() == nil)
  }

  @Test func aWithdrawalThatFailedIsTriedAgainOnTheKeepAlive() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    rig.feed.authorization?(.allowed)
    await rig.reporter.received(fix(at: start))
    await settle()
    rig.target.failure = HarnessCallFailure(message: "The network connection was lost.")
    rig.feed.authorization?(.denied)
    await settle()
    #expect(rig.target.reports.count == 2)
    #expect(rig.reporter.owed.contains(rig.target.placeTargetID))
    rig.target.failure = nil
    rig.reporter.keepAlive()
    await settle()
    #expect(rig.target.reports.count == 3)
    #expect(rig.target.reports.last! == nil)
    #expect(rig.reporter.owed.isEmpty)
  }

  @Test func aWindowAwayWhenSharingStopsIsSentTheWithdrawalWhenItConnects() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await settle()
    rig.target.placeOnline = false
    rig.reporter.enabled = false
    await settle()
    #expect(rig.target.reports.count == 1)
    rig.target.placeOnline = true
    rig.reporter.connected(rig.target)
    await settle()
    #expect(rig.target.reports.count == 2)
    #expect(rig.target.reports.last! == nil)
  }

  @Test func aWithdrawalWaitsForThePlaceInFlightAndLandsAfterIt() async {
    let rig = makeRig(names: sydney)
    rig.target.holds = true
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await settle()
    rig.reporter.enabled = false
    await settle()
    #expect(rig.target.reports.count == 1)
    rig.target.release()
    await settle()
    #expect(rig.target.reports.count == 2)
    #expect(rig.target.reports.last! == nil)
    #expect(rig.reporter.sent.isEmpty)
    #expect(rig.reporter.owed.isEmpty)
  }

  @Test func noSourceIsNotResentOnEveryFix() async {
    let rig = makeRig(names: sydney)
    rig.target.failure = HarnessCallFailure(message: "no", reason: "no-source")
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await settle()
    await rig.reporter.received(fix(north: 20, at: start.addingTimeInterval(1)))
    await settle()
    #expect(rig.target.reports.count == 1)
    #expect(rig.reporter.agentsSee() == .noSourceYet)
  }

  @Test func aFailedGeocodeIsTriedAgainOnlyAfterAMinute() async {
    let rig = makeRig(names: nil)
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    await rig.reporter.received(fix(north: 100, at: start.addingTimeInterval(1)))
    #expect(rig.geocoder.calls == 1)
    rig.reporter.now = { [start] in start.addingTimeInterval(PlaceRules.geocodeRetry + 1) }
    await rig.reporter.received(fix(north: 200, at: start.addingTimeInterval(2)))
    #expect(rig.geocoder.calls == 2)
  }

  @Test func anOlderFixThanTheLatestIsDropped() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    await rig.reporter.received(fix(north: 300, at: start.addingTimeInterval(10)))
    await rig.reporter.received(fix(at: start))
    #expect(rig.reporter.latestFixAt == start.addingTimeInterval(10))
  }

  @Test func nothingIsTakenInTheBackground() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    rig.reporter.background()
    await rig.reporter.received(fix(at: start))
    #expect(rig.reporter.latest == nil)
  }

  @Test func anHourOldFixIsNoLongerCurrent() async {
    let rig = makeRig(names: sydney)
    rig.reporter.foreground()
    await rig.reporter.received(fix(at: start))
    #expect(rig.reporter.current() != nil)
    rig.reporter.now = { [start] in start.addingTimeInterval(PlaceRules.staleAfter) }
    #expect(rig.reporter.current() == nil)
  }

  // MARK: Agents see

  @Test func agentsSeeNotConnectedWaitingThenThePlace() async {
    let rig = makeRig(names: sydney)
    rig.target.placeOnline = false
    rig.reporter.foreground()
    #expect(rig.reporter.agentsSee() == .notConnected)
    rig.target.placeOnline = true
    #expect(rig.reporter.agentsSee() == .waiting)
    rig.target.agentsPlace = DemoPlace.place
    #expect(rig.reporter.agentsSee() == .place(DemoPlace.place))
  }

  @Test func theWordsNameThePlaceOrItsCoordinates() {
    var place = Place(
      lat: -20.5, lon: 140.5, accuracyM: 12, locality: "Exampleton", region: "EX", timeZone: "Asia/Singapore",
      at: "2026-11-27T22:41:07+08:00")
    #expect(PlaceRules.words(place) == "Exampleton, EX · ±12 m · 22:41")
    place.locality = nil
    place.region = nil
    #expect(PlaceRules.words(place) == "-20.50000, 140.50000 · ±12 m · 22:41")
  }

  @Test func theRegionIsTheSuffixOfTheCityWithItsContext() {
    #expect(MapKitPlaceGeocoder.region(city: "Sydney", withContext: "Sydney, NSW") == "NSW")
    #expect(MapKitPlaceGeocoder.region(city: "Sydney", withContext: "Sydney") == nil)
    #expect(MapKitPlaceGeocoder.region(city: nil, withContext: nil) == nil)
  }

  // MARK: The nanoagents' line

  @Test func theNanoagentsAreToldThePlaceOnceThenWhenItChangesThenWhenItGoes() {
    let place = DemoPlace.place
    let first = NanoChatSession.placeLine(place, shown: nil, gone: .stale)
    #expect(first.line == place.line(level: .precise))
    #expect(first.shown == place)
    let same = NanoChatSession.placeLine(place, shown: place, gone: .stale)
    #expect(same.line == nil)
    let gone = NanoChatSession.placeLine(nil, shown: place, gone: .off)
    #expect(gone.line == "[place: no longer shared]")
    #expect(gone.shown == nil)
    #expect(NanoChatSession.placeLine(nil, shown: nil, gone: .stale).line == nil)
  }
}
