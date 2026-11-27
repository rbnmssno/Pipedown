import Foundation

/// What Pipedown remembers between launches. Only levels other than 100% are kept.
enum Preferences {
    private static let defaults = UserDefaults.standard

    /// App levels from 0 to 1, by bundle identifier.
    static var appLevels: [String: Double] {
        get { defaults.dictionary(forKey: "appLevels") as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: "appLevels") }
    }

    /// Site levels from 0 to 1, by host: what a page of that site starts with.
    static var siteLevels: [String: Double] {
        get { defaults.dictionary(forKey: "siteLevels") as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: "siteLevels") }
    }
}
