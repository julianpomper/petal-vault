import SwiftUI

@main
struct VTESTApp: App {
    @StateObject private var model = ContentViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(viewModel: model)
        }
    }
}
