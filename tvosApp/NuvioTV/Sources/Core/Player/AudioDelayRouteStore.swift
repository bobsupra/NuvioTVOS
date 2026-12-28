import AVFoundation
import Foundation

/// Identifies the active media audio output route (HDMI TV/AVR, AirPlay, AirPods/Bluetooth, etc.)
/// so audio delay adjustments can be remembered per device.
struct AudioOutputRouteIdentity: Equatable, Sendable {
    let key: String
    let label: String
    let isBluetooth: Bool

    static func make(portType: AVAudioSession.Port, portName: String) -> AudioOutputRouteIdentity {
        let typeToken = normalizedToken(portType.rawValue)
        let trimmedName = portName.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmedName.isEmpty ? portType.rawValue : trimmedName
        let nameToken = normalizedToken(label).isEmpty ? typeToken : normalizedToken(label)
        let isBluetooth: Bool
        switch portType {
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
            isBluetooth = true
        default:
            isBluetooth = false
        }
        return AudioOutputRouteIdentity(
            key: "port:\(typeToken)|name:\(nameToken)",
            label: label,
            isBluetooth: isBluetooth
        )
    }

    static func current() -> AudioOutputRouteIdentity? {
        #if os(tvOS) || os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let output = outputs.first else { return nil }
        return make(portType: output.portType, portName: output.portName)
        #else
        return nil
        #endif
    }

    private static func normalizedToken(_ value: String) -> String {
        let lowered = value.lowercased()
        let collapsed = lowered
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        return collapsed.unicodeScalars.filter { scalar in
            (scalar.value >= 97 && scalar.value <= 122) ||
            (scalar.value >= 48 && scalar.value <= 57) ||
            scalar == "." || scalar == "_" || scalar == ":" || scalar == "-"
        }.map(String.init).joined()
    }
}

/// Profile-scoped store mapping `AudioOutputRouteIdentity.key` to audio delay in milliseconds.
enum AudioDelayRouteStore {
    static let minDelayMs = -3_000
    static let maxDelayMs = 3_000
    static let routeChangeDebounceSeconds: TimeInterval = 0.7

    static func clamp(_ delayMs: Int) -> Int {
        min(max(delayMs, minDelayMs), maxDelayMs)
    }

    static func loadAll(from store: UserDefaults = ProfileSettings.current) -> [String: Int] {
        guard let data = store.data(forKey: SettingsKey.audioDelayPerDeviceMap),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func delayMs(
        forRouteKey routeKey: String,
        in store: UserDefaults = ProfileSettings.current
    ) -> Int? {
        guard !routeKey.isEmpty,
              let value = loadAll(from: store)[routeKey] else {
            return nil
        }
        return clamp(value)
    }

    static func setDelayMs(
        _ delayMs: Int?,
        forRouteKey routeKey: String,
        in store: UserDefaults = ProfileSettings.current
    ) {
        guard !routeKey.isEmpty else { return }
        var map = loadAll(from: store)
        if let delayMs, delayMs != 0 {
            map[routeKey] = clamp(delayMs)
        } else {
            map.removeValue(forKey: routeKey)
        }
        if map.isEmpty {
            store.removeObject(forKey: SettingsKey.audioDelayPerDeviceMap)
        } else if let encoded = try? JSONEncoder().encode(map) {
            store.set(encoded, forKey: SettingsKey.audioDelayPerDeviceMap)
        }
    }
}
