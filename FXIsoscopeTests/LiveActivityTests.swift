import Foundation
import Testing
import UIKit

@testable import FXIsoscope

/// The "Speak to …" Live Activity's rules (S3 and S5 of the design): the 4-hour replacement,
/// the iPhone gate, the settings' defaults, the content. Starting one in ActivityKit is a
/// hand check on the iPhone.
struct SpeakActivityPolicyTests {
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func noneLiveStartsOne() {
    #expect(SpeakActivityPolicy.plan(liveSince: nil, now: t0) == .start)
  }

  @Test func oneUnderFourHoursOldIsKept() {
    let started = t0.addingTimeInterval(-(4 * 3600 - 1))
    #expect(SpeakActivityPolicy.plan(liveSince: started, now: t0) == .keep)
    #expect(SpeakActivityPolicy.plan(liveSince: t0.addingTimeInterval(-4 * 3600), now: t0) == .keep)
  }

  @Test func oneOverFourHoursOldIsReplaced() {
    let started = t0.addingTimeInterval(-(4 * 3600 + 1))
    #expect(SpeakActivityPolicy.plan(liveSince: started, now: t0) == .replace)
  }

  @Test func onlyTheIPhoneHasIt() {
    #expect(SpeakActivityPolicy.isOffered(idiom: .phone))
    #expect(!SpeakActivityPolicy.isOffered(idiom: .pad))
    #expect(!SpeakActivityPolicy.runs(idiom: .pad, settingOn: true, systemAllows: true, isDemo: false))
    #expect(SpeakActivityPolicy.runs(idiom: .phone, settingOn: true, systemAllows: true, isDemo: false))
  }

  @Test func theSettingIOSAndTheDemoEachStopIt() {
    #expect(!SpeakActivityPolicy.runs(idiom: .phone, settingOn: false, systemAllows: true, isDemo: false))
    #expect(!SpeakActivityPolicy.runs(idiom: .phone, settingOn: true, systemAllows: false, isDemo: false))
    #expect(!SpeakActivityPolicy.runs(idiom: .phone, settingOn: true, systemAllows: true, isDemo: true))
  }

  @Test func theSettingsDefaults() throws {
    let defaults = try #require(UserDefaults(suiteName: "SpeakActivityPolicyTests.defaults"))
    defaults.removePersistentDomain(forName: "SpeakActivityPolicyTests.defaults")
    #expect(SpeakActivitySettings.isOn(defaults), "on by default (D7)")
    #expect(SpeakActivitySettings.showsName(defaults), "the name shows when locked (D6)")
  }

  @Test func theKeyIsMadeOnceAndKept() throws {
    let defaults = try #require(UserDefaults(suiteName: "SpeakActivityPolicyTests.key"))
    defaults.removePersistentDomain(forName: "SpeakActivityPolicyTests.key")
    let key = SpeakActivitySettings.key(defaults)
    #expect(!key.isEmpty)
    #expect(SpeakActivitySettings.key(defaults) == key)
  }

  @Test @MainActor func theControllerAcceptsOnlyItsKey() throws {
    let defaults = try #require(UserDefaults(suiteName: "SpeakActivityPolicyTests.accepts"))
    defaults.removePersistentDomain(forName: "SpeakActivityPolicyTests.accepts")
    let controller = SpeakActivityController(defaults: defaults)
    let key = SpeakActivitySettings.key(defaults)
    #expect(controller.accepts(key: key))
    #expect(!controller.accepts(key: key + "x"))
  }

  /// A tap only opens; a tap on the mic opens dictating (arch backlog 20261127100936).
  @Test @MainActor func aTapCarriesWhetherItDictates() throws {
    let defaults = try #require(UserDefaults(suiteName: "SpeakActivityPolicyTests.tap"))
    defaults.removePersistentDomain(forName: "SpeakActivityPolicyTests.tap")
    let controller = SpeakActivityController(defaults: defaults)
    controller.tapped(dictating: false)
    #expect(controller.pendingTap)
    #expect(!controller.tapDictates)
    controller.tapped(dictating: true)
    #expect(controller.tapDictates)
  }

  @Test func theContentNamesTheConversationItsWindowAndWhenSpokenTo() {
    let pairing = UUID()
    let spoken = t0.addingTimeInterval(-120)
    let recent = QuickRecent(
      pairing: pairing, stamp: "s1", title: "Fix the tabs", subtitle: nil,
      lastActive: t0.addingTimeInterval(-5), lastHuman: spoken)
    let content = SpeakActivityPolicy.content(for: recent, window: "fx-agents", inCar: false, showName: true)
    #expect(content.pairing == pairing)
    #expect(content.stamp == "s1")
    #expect(content.title == "Fix the tabs")
    #expect(content.window == "fx-agents")
    #expect(content.lastSpoken == spoken)
    #expect(!content.inCar)
  }

  @Test func neverSpokenToItShowsWhenLastActive() {
    let active = t0.addingTimeInterval(-5)
    let recent = QuickRecent(
      pairing: UUID(), stamp: "s1", title: "t", subtitle: nil, lastActive: active)
    #expect(
      SpeakActivityPolicy.content(for: recent, window: nil, inCar: true, showName: false).lastSpoken == active)
  }

  @Test func withNoConversationItOpensNothing() {
    let content = SpeakActivityPolicy.content(for: nil, window: nil, inCar: true, showName: false)
    #expect(content.pairing == nil && content.stamp == nil)
    #expect(content.title == SpeakLink.appName)
    #expect(content.inCar)
    #expect(!content.showName)
  }
}

/// The Live Activity's mic starts an FXDictate recording through the composer's
/// `DictateButton`, as one tap on it, only once the app is in front with the composer on
/// screen (opening FXDictate from an app not yet in front can fail).
struct LiveActivityDictationTests {
  @Test func itStartsOnlyWhenAskedInFrontAndOnScreen() {
    #expect(DictateButton.startsNow(asked: true, active: true, onScreen: true))
    #expect(!DictateButton.startsNow(asked: false, active: true, onScreen: true))
    #expect(!DictateButton.startsNow(asked: true, active: false, onScreen: true))
    #expect(!DictateButton.startsNow(asked: true, active: true, onScreen: false))
  }
}

/// Whether a tap on the activity waits for a window's list (reviewer-2: a window coming back
/// from the Lock Screen is usually reconnecting).
@MainActor
struct SpokenListWaitTests {
  @Test func connectingAndReconnectingWindowsAreWaitedFor() {
    #expect(RootView.awaitsSpokenList(.connecting, listed: false))
    #expect(RootView.awaitsSpokenList(.reconnecting("dropped"), listed: false))
  }

  @Test func anOnlineWindowIsWaitedForUntilListed() {
    #expect(RootView.awaitsSpokenList(.online, listed: false))
    #expect(!RootView.awaitsSpokenList(.online, listed: true))
  }

  @Test func aWindowThatCantConnectIsNotWaitedFor() {
    #expect(!RootView.awaitsSpokenList(.unauthorized, listed: false))
    #expect(!RootView.awaitsSpokenList(.notHarness, listed: false))
  }
}
