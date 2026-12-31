import SwiftUI

@main
struct SimHarnessHostApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 8) {
                Text("SimHarness")
                    .font(.headline)
                Text("UI 测试宿主，仅用于驱动 XCUITest")
                    .font(.footnote)
            }
            .padding()
        }
    }
}
