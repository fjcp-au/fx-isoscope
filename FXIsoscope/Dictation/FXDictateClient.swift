// A copy of fx-dictate's iOS/Client/FXDictateClient.swift (fx-dictate 8b118b3), unchanged
// below this note. It's FXDictate's contract: changes go to fx-dictate first, then copy it
// here again.

import Foundation
import Observation
import UIKit

/// FXDictate's client side, for another app of the same team: a button in that app takes what
/// FXDictate has heard, with no keyboard. While FXDictate records (started by the Action Button,
/// or by this button) the button stops it, and the transcript comes back to `onTranscript`. With
/// a fresh transcript waiting, not yet inserted anywhere (stopped from the Action Button or the
/// Live Activity), it takes that. Otherwise it starts a recording: iOS lets nothing but the
/// Action Button start the microphone in the background, so it opens FXDictate, which starts
/// recording and opens `returnURL` straight away, back to the client: a bounce of about a second.
///
/// Self-contained: copy this file into the client app (it's FXDictate's contract, kept in
/// fx-dictate's `iOS/Client/`), and give the app the app group `group.au.fjcp.FXDictate`. The
/// contract is in fx-dictate's technical design, under "Client apps".
@MainActor @Observable
final class FXDictateClient {
    enum State: Equatable {
        /// No app group container: the entitlement is missing, or FXDictate isn't installed.
        case unavailable
        /// Nothing recording, and no transcript waiting.
        case idle
        /// A fresh transcript, not yet inserted anywhere: the button takes it.
        case waiting
        /// FXDictate is recording: the button stops it and takes the transcript.
        case recording
        case transcribing
    }

    static let shared = FXDictateClient()

    private(set) var state = State.unavailable
    /// Called with each transcript the button takes.
    var onTranscript: (String) -> Void = { _ in }
    /// The client's own URL, for FXDictate to open once it's recording; nil, and the button
    /// can't start a recording.
    var returnURL: URL?

    private static let appGroup = "group.au.fjcp.FXDictate"
    private static let transcriptSaved = "au.fjcp.FXDictate.transcript-saved"
    private static let phaseChanged = "au.fjcp.FXDictate.phase-changed"
    private static let stopRequested = "au.fjcp.FXDictate.stop-requested"
    /// A transcript older than this is stale, as FXDictate's keyboard judges it.
    private static let freshFor: TimeInterval = 30
    /// How long a stop may go unanswered before FXDictate is assumed gone.
    private static let stopTimeout: Duration = .seconds(3)

    /// Set by the button's stop: the next transcript saved is this app's.
    private var awaitingTranscript = false
    private var freshnessCheck: Task<Void, Never>?

    private init() {
        observe(Self.phaseChanged) { FXDictateClient.shared.refresh() }
        observe(Self.transcriptSaved) { FXDictateClient.shared.transcriptArrived() }
        refresh()
    }

    /// The button: stop and take, or take what's waiting.
    func grab() {
        refresh()
        switch state {
        case .recording:
            awaitingTranscript = true
            post(Self.stopRequested)
            Task {
                try? await Task.sleep(for: Self.stopTimeout)
                guard awaitingTranscript, phase() == "recording" else { return }
                // FXDictate didn't answer (it crashed, say); its phase file is stale.
                awaitingTranscript = false
                state = .idle
            }
        case .waiting:
            if let transcript = latest(), isWaiting(transcript) { take(transcript) }
        case .transcribing:
            awaitingTranscript = true
        case .idle:
            startRecording()
        case .unavailable:
            break
        }
    }

    /// Whether the button starts a recording when nothing is recording or waiting.
    var canStart: Bool { returnURL != nil }

    /// Opens FXDictate recording, with the way back.
    private func startRecording() {
        guard let returnURL, var record = URLComponents(string: "fxdictate://record") else { return }
        let back = returnURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        record.percentEncodedQueryItems = [URLQueryItem(name: "return", value: back)]
        guard let url = record.url else { return }
        UIApplication.shared.open(url)
    }

    /// Reads FXDictate's phase and latest transcript; call it when this app comes to the
    /// foreground too, as signals posted while it was suspended are lost.
    func refresh() {
        guard container != nil else {
            state = .unavailable
            return
        }
        switch phase() {
        case "recording": state = .recording
        case "transcribing": state = .transcribing
        default:
            guard let transcript = latest(), isWaiting(transcript) else {
                state = .idle
                return
            }
            state = .waiting
            // Goes stale on its own, with no signal to say so.
            freshnessCheck?.cancel()
            let staleIn = Self.freshFor - Date.now.timeIntervalSince(transcript.createdAt)
            freshnessCheck = Task {
                try? await Task.sleep(for: .seconds(max(staleIn, 0) + 0.1))
                guard !Task.isCancelled else { return }
                refresh()
            }
        }
    }

    private func transcriptArrived() {
        guard awaitingTranscript, let transcript = latest(), isWaiting(transcript) else {
            return refresh()
        }
        awaitingTranscript = false
        take(transcript)
    }

    private func take(_ transcript: Transcript) {
        // Marked as inserted, so FXDictate's keyboard won't insert it again.
        if let url = file("last-inserted.txt") {
            try? transcript.id.uuidString.write(to: url, atomically: true, encoding: .utf8)
        }
        onTranscript(transcript.text)
        refresh()
    }

    // MARK: - FXDictate's app group

    private struct Transcript: Decodable {
        var id: UUID
        var text: String
        var createdAt: Date
    }

    private var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroup)
    }

    private func file(_ name: String) -> URL? { container?.appending(path: name) }

    private func phase() -> String {
        guard let url = file("phase.txt") else { return "idle" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? "idle"
    }

    private func latest() -> Transcript? {
        guard let url = file("transcript.json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Transcript.self, from: data)
    }

    private func isWaiting(_ transcript: Transcript) -> Bool {
        let inserted = file("last-inserted.txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return inserted != transcript.id.uuidString
            && Date.now.timeIntervalSince(transcript.createdAt) < Self.freshFor
    }

    // MARK: - Darwin notifications (signals with no payload, across processes)

    private static var handlers: [String: () -> Void] = [:]

    private func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }

    /// The C callback can't capture anything, so handlers are kept by name.
    private func observe(_ name: String, _ handler: @escaping () -> Void) {
        Self.handlers[name] = handler
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, name, _, _ in
                guard let name = name?.rawValue as String? else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { FXDictateClient.handlers[name]?() }
                }
            },
            name as CFString, nil, .deliverImmediately)
    }
}
