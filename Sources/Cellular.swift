import Foundation

/// The mobile network of the emulated devices. It has a name and a signal, but nobody to call.
struct Cellular: Codable, Equatable {
    /// 64-bit iOS always gets to the internet the same way. This is what it shows for that.
    enum Symbol: String, Codable, CaseIterable {
        case automatic, lte, wiFi

        var title: String {
            switch self {
            case .automatic: "Automatic"
            case .lte: "LTE"
            case .wiFi: "Wi-Fi"
            }
        }
    }

    var isOn = true
    var name = "QEMU"
    var bars = 4
    var symbol = Symbol.automatic

    /// The rules of the modem in the engine
    static func isValid(name: String) -> Bool {
        (1...32).contains(name.utf8.count) && !name.unicodeScalars.contains { $0 == "\"" || $0.properties.generalCategory == .control }
    }
}
