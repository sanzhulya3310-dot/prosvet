import Observation

@Observable
final class StartViewModel {
    let title: String
    let versionLine: String
    private(set) var isDoorOpen = false

    init(info: AppInfo) {
        title = info.name
        versionLine = "Версия \(info.version), сборка \(info.build)"
    }

    func openDoor() {
        isDoorOpen = true
    }
}
