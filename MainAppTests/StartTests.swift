import Foundation
import Testing
@testable import MainApp

@MainActor
struct StartTests {
    @Test("Название и версия берутся из настроек сборки")
    func infoComesFromBundle() {
        let info = AppInfo.current
        #expect(!info.name.isEmpty)
        #expect(!info.name.contains("$("))
        #expect(info.version.split(separator: ".").count == 3)
        #expect(Int(info.build) != nil)
    }

    @Test("Экран показывает название и номер сборки")
    func modelShowsInfo() {
        let model = StartViewModel(info: AppInfo(name: "Имя", version: "1.2.3", build: "45"))
        #expect(model.title == "Имя")
        #expect(model.versionLine == "Версия 1.2.3, сборка 45")
    }

    @Test("Дверь открывается один раз и остаётся открытой")
    func doorOpens() {
        let model = StartViewModel(info: .current)
        #expect(!model.isDoorOpen)
        model.openDoor()
        model.openDoor()
        #expect(model.isDoorOpen)
    }
}
