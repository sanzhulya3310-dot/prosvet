import Foundation

/// Название и версия из собранного приложения. Источник один: Config/App.xcconfig.
struct AppInfo: Equatable {
    let name: String
    let version: String
    let build: String

    static let current = AppInfo(dictionary: Bundle.main.infoDictionary ?? [:])

    init(name: String, version: String, build: String) {
        self.name = name
        self.version = version
        self.build = build
    }

    init(dictionary: [String: Any]) {
        self.init(
            name: dictionary["CFBundleDisplayName"] as? String ?? "",
            version: dictionary["CFBundleShortVersionString"] as? String ?? "",
            build: dictionary["CFBundleVersion"] as? String ?? ""
        )
    }
}
