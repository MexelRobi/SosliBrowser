import SwiftUI

/// In-browser tab switcher: the tab bar lives INSIDE the browser view (top),
/// not at app level. Switches between the file browser (root "/") and the
/// bookmarks list. Pushed folder views cover the tab bar as usual.
struct SosliBrowserContainerView: View {
    @ObservedObject var engine: SosliEngine
    @State private var tab: Tab = .browser

    enum Tab { case browser, bookmarks, clean, installcoord }

    var body: some View {
        VStack(spacing: 0) {
            // In-view tab bar
            HStack(spacing: 0) {
                tabButton("BROWSER", tag: .browser)
                tabButton("BOOKMARKS", tag: .bookmarks)
                tabButton("CLEAN", tag: .clean)
                tabButton("INSTALLCOORD", tag: .installcoord)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .background(Color(red: 0.02, green: 0.02, blue: 0.03))

            Divider().background(Color.white.opacity(0.06))

            if tab == .browser {
                SosliSubBrowserView(engine: engine, currentPath: "/")
            } else if tab == .bookmarks {
                BookmarksTabView(engine: engine)
            } else if tab == .clean {
                CacheCleanerView(engine: engine)
            } else {
                InstallCoordTabView(engine: engine)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tabButton(_ title: String, tag: Tab) -> some View {
        Button(action: {
            withAnimation(.easeInOut(duration: 0.15)) { tab = tag }
        }) {
            VStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11, weight: tab == tag ? .medium : .light, design: .monospaced))
                    .tracking(2)
                    .foregroundColor(tab == tag ? .white : .white.opacity(0.4))
                Rectangle()
                    .fill(tab == tag ? Color.white : Color.clear)
                    .frame(height: 1.5)
            }
            .padding(.horizontal, 14)
        }
        .buttonStyle(.plain)
    }
}
