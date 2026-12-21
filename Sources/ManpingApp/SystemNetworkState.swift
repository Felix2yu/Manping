import Combine
import Foundation
import ManpingCore
import Network

/// Tracks the system Low Data Mode for the current network (`NWPath.isConstrained`).
/// macOS keeps this switch per Wi-Fi network, including Personal Hotspot; when it is on the app
/// applies its 低流量模式 automatically without changing the stored manual preference.
@MainActor
final class SystemNetworkState: ObservableObject {
  static let shared = SystemNetworkState()

  @Published private(set) var lowDataMode = false

  private let monitor = NWPathMonitor()
  private let queue = DispatchQueue(label: AppIdentity.bundleIdentifier + ".system-path")
  private var started = false

  private init() {}

  /// Starts observing after the owner has subscribed, so the first path update cannot be missed.
  func start() {
    guard !started else { return }
    started = true
    monitor.pathUpdateHandler = { [weak self] path in
      let constrained = path.isConstrained
      Task { @MainActor [weak self] in
        guard let self, self.lowDataMode != constrained else { return }
        self.lowDataMode = constrained
      }
    }
    monitor.start(queue: queue)
  }
}
