import SwiftUI

/// Section 1 (ACTIONS) — Cache Cleaner.
/// Scans Library/Caches + tmp under every discovered container, shows sizes
/// per container and empties them on demand. Documents/Library untouched.
struct CacheCleanerView: View {
    @ObservedObject var engine: SosliEngine
    @State private var entries: [CacheEntry] = []
    @State private var scanning = false
    @State private var cleanedTotal: Int64 = 0

    struct CacheEntry: Identifiable {
        let id = UUID()
        let path: String
        let name: String
        var cacheSize: Int64
        var tmpSize: Int64
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if entries.isEmpty && !scanning {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 28, weight: .ultraLight)).foregroundColor(.gray)
                    Text("NO CONTAINERS SCANNED")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1).foregroundColor(.white.opacity(0.6))
                    Button(action: { scan() }) {
                        Text("SCAN").font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1).foregroundColor(.white)
                            .padding(.horizontal, 20).padding(.vertical, 8)
                            .background(Capsule().stroke(Color.white.opacity(0.5)))
                    }
                }
            } else {
                List(entries) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.name)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text("Caches: \(byteString(entry.cacheSize))  ·  tmp: \(byteString(entry.tmpSize))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.gray)
                        if entry.cacheSize + entry.tmpSize > 0 {
                            Button(action: { clean(entry) }) {
                                Text("CLEAN")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1)
                                    .foregroundColor(.orange)
                                    .padding(.horizontal, 14).padding(.vertical, 5)
                                    .background(Capsule().stroke(Color.orange.opacity(0.7)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
            if scanning { ProgressView().tint(.white).scaleEffect(1.5) }
        }
        .navigationTitle("CACHE CLEANER")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: { scan() }) {
                    Image(systemName: "arrow.clockwise").foregroundColor(.white)
                }
                Button(action: { cleanAll() }) {
                    Image(systemName: "trash").foregroundColor(.orange)
                }
            }
        }
        .onAppear { if entries.isEmpty { scan() } }
    }

    private func scan() {
        scanning = true
        // The escape must be open before any foreign container can be stat'ed.
        engine.executeIfNeeded {
            engine.scanCaches { result in
                entries = result
                scanning = false
            }
        }
    }

    private func clean(_ entry: CacheEntry) {
        let freed = engine.cleanCache(at: entry.path)
        if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
            cleanedTotal += freed
            entries[idx].cacheSize = 0
            entries[idx].tmpSize = 0
        }
    }

    private func cleanAll() {
        for entry in entries where entry.cacheSize + entry.tmpSize > 0 {
            clean(entry)
        }
    }

    private func byteString(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: bytes)
    }
}
