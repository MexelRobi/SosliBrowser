import SwiftUI

/// Dedicated tab for one-tap access to pinned bookmarks.
/// Bookmarks are stored in the engine (UserDefaults-persisted) and can be
/// removed here with a swipe. Quick Roots offers the common system paths.
struct BookmarksTabView: View {
    @ObservedObject var engine: SosliEngine

    private let quickRoots = [
        NSHomeDirectory(), // Own app sandbox (data container)
        "/",
        "/var",
        "/var/mobile/Containers/Data/Application",
        "/private/var/mobile/Library",
        "/private/var/mobile/Media",
        // MobileGestalt cache — the fixed directory the geod class-12 traversal
        // opens (read/write). Served by GeodPrimitive.
        GeodPrimitive.cacheDirectory,
        // InstallCoordination state tree — the directory the class-13
        // traversal opens (read/write). Served by InstallCoordPrimitive.
        InstallCoordPrimitive.root,
    ]

    var body: some View {
        List {
            if engine.bookmarks.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 28, weight: .ultraLight))
                            .foregroundColor(.gray.opacity(0.5))
                        Text("No bookmarks yet")
                            .font(.system(size: 14, weight: .light, design: .serif))
                            .foregroundColor(.white.opacity(0.7))
                        Text("Open any folder and tap the bookmark icon in the toolbar to pin it here.")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }.listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
            } else {
                Section(header: Text("Bookmarks")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(.gray)) {
                    ForEach(engine.bookmarks, id: \.self) { path in
                        NavigationLink(destination: SosliSubBrowserView(engine: engine, currentPath: path)) {
                            bookmarkRow(path: path, icon: "bookmark.fill", tint: .white.opacity(0.6))
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                engine.toggleBookmark(for: path)
                            } label: { Label("Remove", systemImage: "trash") }
                        }
                    }
                }
            }

            Section(header: Text("Quick Roots")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(.gray)) {
                ForEach(quickRoots, id: \.self) { path in
                    NavigationLink(destination: SosliSubBrowserView(engine: engine, currentPath: path)) {
                        bookmarkRow(path: path, icon: "folder.badge.gearshape", tint: .white)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .background(Color.black)
        .scrollContentBackground(.hidden)
        .navigationTitle("Bookmarks")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func bookmarkRow(path: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .ultraLight))
                .foregroundColor(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text((path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent)
                    .font(.system(size: 14, weight: .light, design: .serif))
                    .foregroundColor(.white)
                Text(path)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.gray)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.vertical, 3)
        .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
    }
}
