import CoreLocation
import Foundation
import MacsSharedCore
import MapKit

/// MapKit's reverse geocoding (`MKReverseGeocodingRequest`, iOS 26): the locality
/// (`cityName`), the region (what `cityWithContext` adds to the city, e.g. "NSW" in Australia),
/// the country (`regionName`) and the place's zone (`MKMapItem.timeZone`).
struct MapKitPlaceGeocoder: PlaceGeocoding {
  func names(lat: Double, lon: Double) async -> PlaceNames? {
    guard let request = MKReverseGeocodingRequest(location: CLLocation(latitude: lat, longitude: lon)),
      let item = try? await request.mapItems.first
    else { return nil }
    let address = item.addressRepresentations
    let city = address?.cityName
    return PlaceNames(
      locality: city, region: Self.region(city: city, withContext: address?.cityWithContext(.short)),
      country: address?.regionName, timeZone: item.timeZone?.identifier)
  }

  /// What `cityWithContext` says after the city: "NSW" for "Newtown, NSW"; nil when it adds
  /// nothing.
  static func region(city: String?, withContext: String?) -> String? {
    guard let withContext, !withContext.isEmpty else { return nil }
    var rest = Substring(withContext)
    if let city, !city.isEmpty, rest.hasPrefix(city) { rest = rest.dropFirst(city.count) }
    let region = rest.trimmingCharacters(in: CharacterSet(charactersIn: ", ").union(.whitespaces))
    return region.isEmpty || region == city ? nil : region
  }
}

/// The demo's place: a fixed fix in Sydney's CBD, named without a geocoder, so the demo
/// and the UI tests never ask iOS for the location.
enum DemoPlace {
  static let fix = PlaceFix(lat: -33.86882, lon: 151.20930, accuracyM: 12, at: Date())
  static let names = PlaceNames(
    locality: "Sydney", region: "NSW", country: "Australia", timeZone: "Australia/Sydney")

  /// The place the demo harness says its agents are given (`place-changed`).
  static var place: Place {
    Place(
      lat: fix.lat, lon: fix.lon, accuracyM: fix.accuracyM, locality: names.locality,
      region: names.region, country: names.country, timeZone: "Australia/Sydney",
      at: PlaceRules.at(Date(), in: TimeZone(identifier: "Australia/Sydney") ?? .current),
      sourceName: "iPhone 17 Pro")
  }
}

/// A feed that gives the demo's fix once, allowed.
@MainActor
final class DemoPlaceFeed: PlaceFeed {
  func start(
    fix: @escaping @MainActor (PlaceFix) -> Void,
    authorization: @escaping @MainActor (PlaceAuthorization) -> Void
  ) {
    authorization(.allowed)
    var demo = DemoPlace.fix
    demo.at = Date()
    fix(demo)
  }

  func stop() {}
}

/// The demo's geocoder: its fixed names.
struct DemoPlaceGeocoder: PlaceGeocoding {
  func names(lat: Double, lon: Double) async -> PlaceNames? { DemoPlace.names }
}
