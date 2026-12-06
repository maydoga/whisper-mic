import Foundation
import IOKit.ps

/// The internal battery, read from the same source as the battery icon in the menu
/// bar. Keep Awake shows it because an empty battery is the one thing that still turns
/// the Mac off: no setting holds back a shutdown at 0%.
struct Battery {
    let percent: Int
    let isOnPower: Bool
    let isCharging: Bool
    /// Nil while macOS is still estimating, and whenever it is on power.
    let minutesLeft: Int?

    /// Below this, on battery, the menu says to plug in.
    static let lowPercent = 20

    var isLow: Bool { !isOnPower && percent <= Self.lowPercent }

    /// Nil on a Mac without a battery.
    static var current: Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                as? [String: Any],
                description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }

            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let minutes = description[kIOPSTimeToEmptyKey] as? Int ?? -1
            let isOnPower = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return Battery(
                percent: max > 0 ? current * 100 / max : current,
                isOnPower: isOnPower,
                isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
                minutesLeft: !isOnPower && minutes > 0 ? minutes : nil
            )
        }
        return nil
    }
}
