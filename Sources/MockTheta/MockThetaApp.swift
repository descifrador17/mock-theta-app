import SwiftUI

@main
struct MockThetaApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("Mock THETA") {
            ContentView()
                .environment(model)
                .frame(minWidth: 980, minHeight: 640)
        }
    }
}
