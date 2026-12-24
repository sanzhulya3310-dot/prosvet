import SwiftUI

@main
struct MainApp: App {
    var body: some Scene {
        WindowGroup {
            StartView(model: StartViewModel(info: .current))
        }
    }
}
