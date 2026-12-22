import SwiftUI

@main struct VoceApp: App {
    var body: some Scene { WindowGroup { Home(model: .shared).preferredColorScheme(.dark) } }
}
