import Foundation

/// The three UI layouts the app ships, chosen once per launch: ordinary
/// iPhone, hinged Duo, and iPad. Each family owns its presets and family-only
/// views under `Views/Phone`, `Views/Duo` and `Views/iPad`; the feature code
/// below the app root stays shared.
///
/// The decision is deliberately *not* the hinge interaction or the window size:
/// iOS 27 delivers hinge updates on ordinary iPhones too, and an iPad is a
/// regular-width window even in a phone-sized Split View. The family is
/// resolved from the device model at the app root and only its concrete layout
/// policies reach shared screens.
enum MobileLayoutFamily: String, Sendable, Equatable {
    case phone
    case duo
    case ipad
}

enum MobileLayoutResolver {
    /// Hinged phone models that run the Duo layout. A new Duo model needs one
    /// entry here; nothing else in the phone layout has to change.
    static let duoModels: Set<String> = ["iPhone19,4"]

    /// iPad models report an `iPad…` machine identifier (for example
    /// `iPad16,3`) on device and Simulator alike. This covers every iPad
    /// generation without depending on window width or multitasking.
    static let ipadModelPrefix = "iPad"

    /// Debug override so every layout can be exercised on one simulator:
    /// `--filmsim-layout phone` / `--filmsim-layout duo` / `--filmsim-layout ipad`.
    static let overrideArgument = "--filmsim-layout"

    static func resolve(modelIdentifier: String) -> MobileLayoutFamily {
        if modelIdentifier.hasPrefix(ipadModelPrefix) { return .ipad }
        return duoModels.contains(modelIdentifier) ? .duo : .phone
    }

    static func current(arguments: [String] = ProcessInfo.processInfo.arguments,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> MobileLayoutFamily {
        if let index = arguments.firstIndex(of: overrideArgument), index + 1 < arguments.count,
           let forced = MobileLayoutFamily(rawValue: arguments[index + 1]) {
            return forced
        }
        return resolve(modelIdentifier: modelIdentifier(environment: environment))
    }

    static func modelIdentifier(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let simulated = environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return simulated
        }
        var system = utsname()
        guard uname(&system) == 0 else { return "" }
        return withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
