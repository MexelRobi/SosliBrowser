import SwiftUI

/// Section 1 (ACTIONS) — Cache Cleaner.
/// Scans Library/Caches + tmp under every discovered container, shows sizes
/// per container and empties them on demand. Documents/Library untouched.
struct CacheCleanerView: View {
    @ObservedObject var engine: SosliEngine
    @State private var entries: [CacheEntry] = []
    @State private var scanning = false
    @State private var cleanedTotal: Int64 = 0
    @State private var selectedEntry: CacheEntry?

    struct TopFile: Identifiable, Hashable {
        let id = UUID()
        let name: String
        let size: Int64
    }

    struct CacheEntry: Identifiable, Hashable {
        let id = UUID()
        let path: String
        let name: String
        var cacheSize: Int64
        var tmpSize: Int64
        var topFiles: [TopFile] = []
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if entries.isEmpty && !scanning && engine.lastCacheScanSummary.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 28, weight: .ultraLight)).foregroundColor(.gray)
                    Text("NO CONTAINERS SCANNED")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1).foregroundColor(.white.opacity(0.6))
                    if !engine.lastCacheScanSummary.isEmpty {
                        Text(engine.lastCacheScanSummary)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        if engine.activeHandles.isEmpty {
                            Text("ESCAPE NOT GRANTED — RUN EXPLOIT FIRST")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1)
                                .foregroundColor(.orange)
                        }
                    }
                    Button(action: { scan() }) {
                        Text("SCAN").font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1).foregroundColor(.white)
                            .padding(.horizontal, 20).padding(.vertical, 8)
                            .background(Capsule().stroke(Color.white.opacity(0.5)))
                    }
                }
            } else if !scanning && entries.isEmpty {
                // Scan ran but nothing reachable — show why instead of a blank list.
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 28, weight: .ultraLight)).foregroundColor(.orange)
                    Text("0 CONTAINERS REACHABLE")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1).foregroundColor(.white)
                    Text(engine.lastCacheScanSummary)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button(action: { scan() }) {
                        Text("RESCAN").font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1).foregroundColor(.white)
                            .padding(.horizontal, 20).padding(.vertical, 8)
                            .background(Capsule().stroke(Color.white.opacity(0.5)))
                    }
                }
            } else if scanning {
                // Live progress while the scan runs.
                VStack(spacing: 14) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.orange)
                        .scaleEffect(1.4)
                    Text(engine.cacheScanPhase.isEmpty ? "SCANNING" : engine.cacheScanPhase)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .tracking(1)
                        .foregroundColor(.white)
                    if engine.cacheScanTotal > 0 {
                        let fraction = Double(engine.cacheScanDone) / Double(engine.cacheScanTotal)
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                            .tint(.orange)
                            .frame(maxWidth: 220)
                        Text("\(engine.cacheScanDone) / \(engine.cacheScanTotal) CONTAINERS")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.gray)
                    } else {
                        Text("…")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.gray)
                    }
                }
            } else {
                List(entries) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.name)
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Spacer()
                            Text(byteString(entry.cacheSize))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(.orange)
                        }
                        if !entry.topFiles.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(entry.topFiles) { file in
                                    HStack {
                                        Text(file.name)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.gray)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(byteString(file.size))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.white.opacity(0.5))
                                    }
                                }
                            }
                            .padding(.leading, 6)
                        }
                        if entry.cacheSize > 0 {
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
                    .contentShape(Rectangle())
                    .onTapGesture { selectedEntry = entry }
                    .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        .navigationDestination(item: $selectedEntry) { entry in
            CacheDomainDetailView(engine: engine, entry: entry)
        }
        .navigationTitle("CACHE CLEANER")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: { scan() }) {
                    Image(systemName: "arrow.clockwise").foregroundColor(.white)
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

    private func byteString(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: bytes)
    }
}

// MARK: - Domain detail

/// Tapping a cache domain opens this: every file in the domain,
/// sorted by size descending.
struct CacheDomainDetailView: View {
    @ObservedObject var engine: SosliEngine
    let entry: CacheCleanerView.CacheEntry

    @State private var files: [(path: String, size: Int64)] = []
    @State private var loading = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loading {
                ProgressView().tint(.white).scaleEffect(1.4)
            } else if files.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 28, weight: .ultraLight)).foregroundColor(.gray)
                    Text("NO FILES")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .tracking(1).foregroundColor(.white.opacity(0.6))
                }
            } else {
                List {
                    Section {
                        HStack {
                            Text("TOTAL")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .tracking(1).foregroundColor(.gray)
                            Spacer()
                            Text(byteString(entry.cacheSize))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(.orange)
                        }
                        .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
                    }
                    Section("\(files.count) FILES") {
                        ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                            HStack {
                                Text(file.path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                                Spacer()
                                Text(byteString(file.size))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.gray)
                            }
                            .padding(.vertical, 2)
                            .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            engine.listCacheDomain(entry.path) { result in
                files = result
                loading = false
            }
        }
    }

    private func byteString(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: bytes)
    }
}
