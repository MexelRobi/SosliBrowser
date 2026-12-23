import SwiftUI
import Darwin

/// Recursive search sheet ("QUICK SCAN"). Opened from the browser's ⋯ menu.
///
/// Everything here is opt-in: name pattern, size constraint, time window,
/// depth and symlink following. The scan streams results while it walks, so a
/// slow path shows hits immediately instead of after 30 seconds.
struct SosliScanView: View {
    @ObservedObject var engine: SosliEngine
    let startPath: String
    /// Called when the user picks a hit and wants to browse it.
    var onOpen: (String) -> Void

    @Environment(\.dismiss) var dismiss

    @State private var text = ""
    @State private var nameMode: SosliNameMatchMode = .substring
    @State private var sizeEnabled = false
    @State private var sizeOperator: SizeOperator = .exactly
    @State private var sizeValue = ""
    @State private var sizeUpper = ""
    @State private var timeEnabled = false
    @State private var timeMinutes = 60
    @State private var recursive = true
    @State private var depthLimited = false
    @State private var depth = 3
    @State private var followSymlinks = false
    @State private var wantFiles = true
    @State private var wantDirectories = true
    @State private var ignoreHidden = false
    @State private var root = ""
    @State private var hasRun = false
    @State private var showRootEditor = false
    @State private var previewItem: SosliFileItem?

    enum SizeOperator: String, CaseIterable, Identifiable {
        case exactly = "=="
        case atLeast = ">="
        case atMost  = "<="
        case between = ".."
        var id: String { rawValue }
        var label: String {
            switch self {
            case .exactly: return "exactly"
            case .atLeast: return "at least"
            case .atMost:  return "at most"
            case .between: return "between"
            }
        }
    }

    private var query: SosliScanQuery {
        var q = SosliScanQuery()
        q.text = text
        q.nameMode = nameMode
        q.recursive = recursive
        q.maxDepth = depthLimited ? depth : nil
        q.followSymlinks = followSymlinks
        q.wantFiles = wantFiles
        q.wantDirectories = wantDirectories
        q.ignoreHidden = ignoreHidden
        q.modifiedWithinMinutes = timeEnabled ? timeMinutes : nil

        if sizeEnabled, let primary = Int64(sizeValue.trimmingCharacters(in: .whitespaces)) {
            switch sizeOperator {
            case .exactly: q.size = .exactly(primary)
            case .atLeast: q.size = .atLeast(primary)
            case .atMost:  q.size = .atMost(primary)
            case .between:
                let upper = Int64(sizeUpper.trimmingCharacters(in: .whitespaces)) ?? primary
                q.size = .between(min(primary, upper), max(primary, upper))
            }
        }
        return q
    }

    private var canRun: Bool {
        // A bare recursive walk is allowed — it acts as a directory census.
        !engine.scanRunning
    }

    /// Plain-language explanation of what the current depth setting means.
    private var depthDescription: String {
        switch depth {
        case 0:  return "Root folder only — no descent at all."
        case 1:  return "Root plus its direct children."
        default: return "Root plus \(depth) levels of subfolders."
        }
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color.black.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        rootCard
                        nameCard
                        if recursive { depthCard }
                        filterCard
                        optionsCard
                        actionRow
                        if hasRun { resultsCard }
                    }
                    .padding(14)
                }
            }
            .navigationTitle("SCAN")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.6))
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
        .navigationViewStyle(.stack)
        .onAppear { if root.isEmpty { root = startPath } }
        .sheet(item: $previewItem) { item in
            SosliFileInfoView(item: item)
        }
    }

    // MARK: - Cards

    private var rootCard: some View {
        card(title: "ROOT", symbol: "folder") {
            VStack(alignment: .leading, spacing: 8) {
                Text(root)
                    .font(.system(size: 11, weight: .light, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(3)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    smallButton("CURRENT", tint: .white) { root = startPath }
                    smallButton("PARENT", tint: .gray) {
                        let p = (root as NSString).deletingLastPathComponent
                        if !p.isEmpty, p != root { root = p }
                    }
                    smallButton("EDIT", tint: .gray) { showRootEditor = true }
                    Spacer()
                }
            }
        }
        .alert("Scan Root", isPresented: $showRootEditor) {
            TextField("/var/mobile/...", text: $root)
            Button("Cancel", role: .cancel) {}
            Button("Set") { if root.isEmpty { root = "/" } }
        }
    }

    private var nameCard: some View {
        card(title: "NAME", symbol: "textformat") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("substring, exact name, glob or UUID", text: $text)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.white)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.05)))

                Picker("", selection: $nameMode) {
                    ForEach(SosliNameMatchMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    private var depthCard: some View {
        card(title: "DEPTH", symbol: "arrow.down.right") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $depthLimited) {
                    Text("Limit how deep the scan goes")
                        .font(.system(size: 12, weight: .light, design: .serif))
                        .foregroundColor(.white.opacity(0.85))
                }
                .tint(.white)

                if depthLimited {
                    HStack(spacing: 10) {
                        Text("DEPTH")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundColor(.gray)
                        Stepper(value: $depth, in: 0...32) {
                            Text("\(depth) level\(depth == 1 ? "" : "s")")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.white)
                        }
                        .tint(.white)
                    }
                    Text(depthDescription)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray)
                } else {
                    Text("Unlimited — bounded only by the safety caps (400k entries / 45 s).")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray)
                }
            }
        }
    }

    private var filterCard: some View {
        card(title: "FILTERS", symbol: "line.3.horizontal.decrease") {
            VStack(alignment: .leading, spacing: 14) {
                // Size
                Toggle(isOn: $sizeEnabled) {
                    Text("Size constraint")
                        .font(.system(size: 12, weight: .light, design: .serif))
                        .foregroundColor(.white.opacity(0.85))
                }
                .tint(.white)

                if sizeEnabled {
                    HStack(spacing: 8) {
                        Picker("", selection: $sizeOperator) {
                            ForEach(SizeOperator.allCases) { op in
                                Text(op.rawValue).tag(op)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 150)
                        TextField("bytes", text: $sizeValue)
                            .keyboardType(.numberPad)
                            .font(.system(size: 12, design: .monospaced))
                            .padding(7)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.05)))
                        if sizeOperator == .between {
                            TextField("max", text: $sizeUpper)
                                .keyboardType(.numberPad)
                                .font(.system(size: 12, design: .monospaced))
                                .padding(7)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.05)))
                        }
                    }
                    Text(sizeOperator.label)
                        .font(.system(size: 9, design: .monospaced)).foregroundColor(.gray)
                }

                Divider().background(Color.white.opacity(0.07))

                // Time
                Toggle(isOn: $timeEnabled) {
                    Text("Modified recently")
                        .font(.system(size: 12, weight: .light, design: .serif))
                        .foregroundColor(.white.opacity(0.85))
                }
                .tint(.white)

                if timeEnabled {
                    HStack(spacing: 8) {
                        ForEach([15, 60, 360, 1440], id: \.self) { minutes in
                            smallButton(minutes < 60 ? "\(minutes)m" : (minutes < 1440 ? "\(minutes / 60)h" : "\(minutes / 1440)d"),
                                        tint: timeMinutes == minutes ? .white : .gray) {
                                timeMinutes = minutes
                            }
                        }
                    }
                }
            }
        }
    }

    private var optionsCard: some View {
        card(title: "OPTIONS", symbol: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $recursive) {
                    optionLabel("Recursive", "Descend into subdirectories")
                }.tint(.white)
                Toggle(isOn: $followSymlinks) {
                    optionLabel("Follow symlinks", "Cycle-protected; off by default")
                }.tint(.white)
                Toggle(isOn: $wantFiles) { optionLabel("Files", nil) }.tint(.white)
                Toggle(isOn: $wantDirectories) { optionLabel("Directories", nil) }.tint(.white)
                Toggle(isOn: $ignoreHidden) { optionLabel("Skip hidden", "Ignore names starting with .") }.tint(.white)
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button(action: startScan) {
                Text(engine.scanRunning ? "SCANNING…" : "START SCAN")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced)).tracking(1.5)
                    .foregroundColor(canRun ? .black : .gray)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(canRun ? Color.white : Color.white.opacity(0.08))
            }
            .disabled(!canRun)

            if engine.scanRunning {
                Button(action: { engine.cancelScan() }) {
                    Text("STOP")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced)).tracking(1.5)
                        .foregroundColor(.white)
                        .padding(.horizontal, 18).padding(.vertical, 13)
                        .background(RoundedRectangle(cornerRadius: 1).stroke(Color.red.opacity(0.7)))
                }
            }
        }
    }

    private var resultsCard: some View {
        card(title: "RESULTS", symbol: "magnifyingglass") {
            VStack(alignment: .leading, spacing: 10) {
                Text(engine.scanRunning ? engine.scanProgress.line : "\(engine.scanMatches.count) matches")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(engine.scanRunning ? .orange : .white)

                if engine.scanRunning {
                    ProgressView(value: progressFraction)
                        .tint(.white)
                    Text(engine.scanProgress.currentPath)
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundColor(.gray)
                        .lineLimit(1).truncationMode(.head)
                }

                if !engine.scanMatches.isEmpty {
                    resultList
                } else if !engine.scanRunning {
                    Text("No matches.")
                        .font(.system(size: 11, design: .monospaced)).foregroundColor(.gray)
                }
            }
        }
    }

    /// Only the newest 200 hits are rendered — the sheet stays responsive on a
    /// 20k-match scan, and narrowing the filters is the intended next step.
    private var resultList: some View {
        let shown = Array(engine.scanMatches.prefix(200))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(shown) { item in
                Button {
                    if let destination = SosliEngine.folderDestination(for: item) {
                        onOpen(destination); dismiss()
                    } else {
                        previewItem = item
                    }
                } label: {
                    scanRow(item)
                }
                .buttonStyle(.plain)
                Divider().background(Color.white.opacity(0.05))
            }
            if engine.scanMatches.count > shown.count {
                Text("… \(engine.scanMatches.count - shown.count) more — refine the filters")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.gray)
                    .padding(.top, 8)
            }
        }
    }

    private var progressFraction: Double {
        let p = engine.scanProgress
        guard p.scannedEntries > 0 else { return 0 }
        return min(1.0, Double(p.scannedEntries) / 400_000.0)
    }

    private func scanRow(_ item: SosliFileItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.isLocked ? "lock" : (item.isSymlink ? "arrow.turn.up.right" : item.kind.symbol))
                .font(.system(size: 12, weight: .ultraLight))
                .foregroundColor(item.isLocked ? .orange : .white.opacity(0.7))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 12, weight: .light, design: .serif))
                    .foregroundColor(item.isLocked ? .white.opacity(0.45) : .white)
                    .lineLimit(1).truncationMode(.middle)
                Text(item.path)
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundColor(.gray)
                    .lineLimit(1).truncationMode(.head)
                Text(item.detailLine)
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundColor(item.isLocked ? .orange.opacity(0.7) : .white.opacity(0.45))
            }
            Spacer()
        }
        .padding(.vertical, 3)
    }

    // MARK: - Building blocks

    private func card<Content: View>(title: String, symbol: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 9, weight: .ultraLight))
                Text(title).font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(2)
            }
            .foregroundColor(.gray)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color(red: 0.05, green: 0.05, blue: 0.07)))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.06), lineWidth: 0.5))
    }

    private func smallButton(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1)
                .foregroundColor(tint)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().stroke(tint.opacity(0.45)))
        }
        .buttonStyle(.plain)
    }

    private func optionLabel(_ title: String, _ subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 12, weight: .light, design: .serif))
                .foregroundColor(.white.opacity(0.85))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundColor(.gray)
            }
        }
    }

    private func startScan() {
        let q = query
        guard !(q.text.isEmpty && q.size == .any && q.modifiedWithinMinutes == nil && !q.recursive) else { return }
        hasRun = true
        engine.scan(root: root, query: q)
    }
}

// SosliFileItem is Identifiable, so `.sheet(item:)` needs nothing extra.
