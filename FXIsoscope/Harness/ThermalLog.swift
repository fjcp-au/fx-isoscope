import FXLog
import Foundation

/// How hot the phone says it is (item 231937). Every 30 s a line goes to the app's log files
/// (`AppLog`, category `thermal`), not to the connection log, which holds only 300 lines.
/// The connection log gets a line when the thermal state or Low Power Mode changes, and one
/// every 5 minutes, so the user's share after a 20 minute run shows when the phone heated and
/// what the app was doing then.
@MainActor
final class ThermalLog {
  static let shared = ThermalLog()
  static let interval: Duration = .seconds(30)
  /// Every this many ticks of `interval`, the connection log gets a line though nothing changed.
  static let connectionLogEvery = 10

  private let logger = FXLog.Logger(category: "thermal")
  private var task: Task<Void, Never>?
  private var observers: [NSObjectProtocol] = []
  private var lastLine = ""

  /// Starts the log; calling it again does nothing. Never in demo mode.
  func start() {
    guard task == nil else { return }
    let center = NotificationCenter.default
    for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
      observers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.noteChange() }
        })
    }
    lastLine = Self.current()
    task = Task { [weak self] in
      var tick = 0
      while !Task.isCancelled {
        guard let self else { return }
        // A change that came while the app was suspended is then not reported again later.
        lastLine = Self.current()
        if tick % Self.connectionLogEvery == 0 {
          ConnectionLog.record(Self.current())
        } else {
          logger.info(Self.current())
        }
        tick += 1
        try? await Task.sleep(for: Self.interval)
      }
    }
  }

  private func noteChange() {
    let line = Self.current()
    guard line != lastLine else { return }
    lastLine = line
    ConnectionLog.record("\(line) (changed)")
  }

  private static func current() -> String {
    let info = ProcessInfo.processInfo
    return line(state: info.thermalState, lowPower: info.isLowPowerModeEnabled)
  }

  /// `thermal: serious, low power: off`.
  nonisolated static func line(state: ProcessInfo.ThermalState, lowPower: Bool) -> String {
    "thermal: \(name(state)), low power: \(lowPower ? "on" : "off")"
  }

  nonisolated static func name(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: "nominal"
    case .fair: "fair"
    case .serious: "serious"
    case .critical: "critical"
    @unknown default: "unknown"
    }
  }
}
