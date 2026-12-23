






import SwiftUI
import UIKit

@main
struct SosliBrowserApp: App {

    init() {
        // The whole app is black, so a default (blue) caret and selection
        // handle are hard to see. UIKit's appearance proxy reaches the fields
        // SwiftUI's `.tint` cannot: alert text fields, the searchable bar's
        // internal field, and any wrapped UITextView.
        UITextField.appearance().tintColor = .white
        UITextView.appearance().tintColor = .white
        UISearchBar.appearance().tintColor = .white
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
                // SwiftUI-level caret + selection tint for TextField,
                // TextEditor and .searchable.
                .tint(.white)
                .accentColor(.white)
        }
    }
}
