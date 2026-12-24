import SwiftUI
import Darwin

struct SosliRootBrowserView: View {
    @ObservedObject var engine: SosliEngine

    private let quickRoots = [
        "/",
        "/var",
        "/var/mobile/Containers/Data/Application",
        "/private/var/mobile/Library",
        "/private/var/mobile/Media",
        "/private/var/mobile/Containers"
    ]

    var body: some View {
        List {
            Section(header: Text("App Utilities").font(.system(size: 10, design: .monospaced)).foregroundColor(.gray)) {
                // Shortcut directly into our own data container
                NavigationLink(destination: SosliSubBrowserView(engine: engine, currentPath: NSHomeDirectory())) {
                    HStack(spacing: 16) {
                        Image(systemName: "arrow.up.forward.app").font(.system(size: 14, weight: .ultraLight)).foregroundColor(.white)
                        Text("Open App Sandbox Container").font(.system(size: 13, weight: .light, design: .serif)).foregroundColor(.white)
                    }
                }
            }.listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))

            if engine.bookmarks.isEmpty {
                Section(header: Text("Bookmarks").font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundColor(.gray)) {
                    VStack(spacing: 8) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 22, weight: .ultraLight))
                            .foregroundColor(.gray.opacity(0.5))
                        Text("No bookmarks yet — tap the bookmark icon in any folder to pin it here.")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }.listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
            } else {
                Section(header: Text("Bookmarks").font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundColor(.gray)) {
                    ForEach(engine.bookmarks, id: \.self) { bPath in
                        NavigationLink(destination: SosliSubBrowserView(engine: engine, currentPath: bPath)) {
                            HStack {
                                Image(systemName: "bookmark.fill").font(.caption).foregroundColor(.white.opacity(0.6))
                                Text((bPath as NSString).lastPathComponent).font(.system(size: 13, weight: .light, design: .serif)).foregroundColor(.white)
                                Spacer()
                                Text(bPath).font(.system(size: 9, design: .monospaced)).foregroundColor(.gray).lineLimit(1).truncationMode(.head)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                engine.toggleBookmark(for: bPath)
                            } label: { Label("Remove", systemImage: "trash") }
                        }
                        .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
                    }
                }
            }

            Section(header: Text("Quick Roots").font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundColor(.gray)) {
                ForEach(quickRoots, id: \.self) { rootPath in
                    NavigationLink(destination: SosliSubBrowserView(engine: engine, currentPath: rootPath)) {
                        HStack(spacing: 14) {
                            Image(systemName: "folder.badge.gearshape").font(.system(size: 13, weight: .ultraLight)).foregroundColor(.white)
                            VStack(alignment: .leading, spacing: 2) {
                                Text((rootPath as NSString).lastPathComponent.isEmpty ? rootPath : (rootPath as NSString).lastPathComponent)
                                    .font(.system(size: 13, weight: .light, design: .serif)).foregroundColor(.white)
                                Text(rootPath).font(.system(size: 9, design: .monospaced)).foregroundColor(.gray).lineLimit(1).truncationMode(.head)
                            }
                        }
                        .padding(.vertical, 3)
                    }.listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
                }
            }

            Section(header: Text("File System Roots").font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundColor(.gray)) {
                ForEach(engine.activeRoots, id: \.self) { rootPath in
                    NavigationLink(destination: SosliBranchBrowserView(engine: engine, currentPath: rootPath)) {
                        HStack(spacing: 16) {
                            Image(systemName: "folder.badge.gearshape").font(.system(size: 14, weight: .ultraLight)).foregroundColor(.white)
                            Text(rootPath).font(.system(size: 12, weight: .light, design: .monospaced)).foregroundColor(.white)
                        }.padding(.vertical, 4)
                    }
                }
            }.listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
        }
        .listStyle(.insetGrouped)
        .background(Color.black).scrollContentBackground(.hidden)
        .navigationTitle("Root Map").navigationBarTitleDisplayMode(.inline)
    }
}

struct SosliBranchBrowserView: View {
    @ObservedObject var engine: SosliEngine
    let currentPath: String
    @State private var searchText = ""
    @State private var isSearchingGlobal = false
    @State private var globalResults: [SosliFileItem] = []
    @State private var searchTask: DispatchWorkItem?

    private var filteredContainers: [String] {
        let base = engine.discoveredContainers.filter { $0.hasPrefix(currentPath) }
        if searchText.isEmpty || isSearchingGlobal { return base }
        return base.filter { $0.lowercased().contains(searchText.lowercased()) }
    }

    var body: some View {
        List {
            if isSearchingGlobal {
                Section(header: Text("Global iPhone Search Results").font(.system(size: 9, design: .monospaced)).foregroundColor(.gray)) {
                    ForEach(globalResults) { item in
                        NavigationLink(destination: SosliSubBrowserView(engine: engine, currentPath: item.path)) {
                            HStack {
                                Image(systemName: "doc.text.magnifyingglass").font(.caption).foregroundColor(.orange)
                                Text(item.name).font(.system(size: 13, weight: .light)).foregroundColor(.white)
                                Spacer()
                                Text(item.path).font(.system(size: 8, design: .monospaced)).foregroundColor(.gray).lineLimit(1)
                            }
                        }
                    }
                }.listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
            } else {
                Section {
                    ForEach(filteredContainers, id: \.self) { path in
                        NavigationLink(destination: SosliSubBrowserView(engine: engine, currentPath: path)) {
                            HStack(spacing: 16) {
                                Image(systemName: "cube.transparent").font(.system(size: 14, weight: .ultraLight)).foregroundColor(.white.opacity(0.7))
                                Text((path as NSString).lastPathComponent).font(.system(size: 11, weight: .light, design: .monospaced)).foregroundColor(.white).lineLimit(1).truncationMode(.middle)
                            }.padding(.vertical, 4)
                        }
                    }.listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
                }
            }
        }
        .listStyle(.insetGrouped).background(Color.black).scrollContentBackground(.hidden)
        .searchable(text: $searchText, prompt: "Search everywhere...")
        .onChange(of: searchText) { _, newValue in
            // Debounce: a recursive container walk must not restart on every
            // keystroke. 450 ms is long enough to finish typing a fragment.
            searchTask?.cancel()
            if newValue.count <= 2 {
                engine.cancelScan()
                isSearchingGlobal = false
                globalResults.removeAll()
                return
            }
            let task = DispatchWorkItem {
                isSearchingGlobal = true
                runGlobalSearch(query: newValue)
            }
            searchTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: task)
        }
        .navigationTitle((currentPath as NSString).lastPathComponent)
    }

    /// Recursive, escape-aware name search across every discovered container.
    /// Each root gets its own bounded scan so one huge container cannot eat the
    /// whole budget; results merge with path de-duplication.
    private func runGlobalSearch(query: String) {
        var scanQuery = SosliScanQuery()
        scanQuery.text = query
        scanQuery.nameMode = (UUID(uuidString: query) != nil || query.count >= 8) ? .uuid : .substring
        scanQuery.wantFiles = true
        scanQuery.wantDirectories = true
        scanQuery.ignoreHidden = true
        scanQuery.recursive = true
        scanQuery.maxDepth = 6   // container roots are shallow; deep Media is noise
        engine.scanAllContainers(query: scanQuery) { results in
            self.globalResults = results
        }
    }
}
struct SosliSubBrowserView: View {
    @ObservedObject var engine: SosliEngine
    @State var currentPath: String
    @State private var items: [SosliFileItem] = []
    @State private var searchText = ""
    @State private var inputName = ""
    @State private var inputTarget = ""
    @State private var showCreateDir = false
    @State private var showCreateFile = false
    @State private var showSymlink = false
    @State private var showRename = false
    @State private var selectedItem: SosliFileItem?
    @State private var internalLoading = false
    /// Guards against fetching twice: `onAppear` and `onChange(of: currentPath)`
    /// both fire for the same initial path, and each fetch is a full listing.
    @State private var didLoad = false
    /// Cached result of filteredItems. A reference box, not @State: writing
    /// state while computing `body` would schedule an update from inside a
    /// render. The cache is a pure memo, so it needs no redraw.
    private let listCache = ListCache()
    @State private var showPathBar = false
    @State private var pathInput = ""
    @State private var showScan = false
    @State private var zipProgress: Int?
    @State private var shareBox: SosliShareBox?
    @State private var alertMessage: String?

    /// Quick-access destinations from the spec — the three places that matter
    /// most during a triage pass over a device.
    private static let quickBookmarks: [(title: String, path: String)] = [
        ("SMS",     "/private/var/mobile/Library/SMS/"),
        ("AppGroup", "/var/mobile/Containers/Shared/AppGroup/"),
        ("Caches",  "/var/mobile/Library/Caches/"),
    ]

    /// Filtered + sorted rows, recomputed only when an input actually changes.
    ///
    /// Sorting is O(n log n) with string comparisons, and SwiftUI evaluates
    /// `body` far more often than the data changes (every keystroke elsewhere,
    /// every scroll tick that touches state). Caching on a key of the inputs
    /// keeps a 5000-entry folder cheap to re-render.
    private var filteredItems: [SosliFileItem] {
        let key = "\(items.count)|\(searchText)|\(engine.showHiddenFiles)|\(engine.sortMode.rawValue)|\(items.first?.path ?? "")"
        if let cached = listCache.get(key) { return cached }

        var list = items
        if !engine.showHiddenFiles {
            list = list.filter { !$0.name.hasPrefix(".") }
        }
        if !searchText.isEmpty {
            let needle = searchText.lowercased()
            list = list.filter { item in
                item.name.localizedCaseInsensitiveContains(searchText)
                || SosliScanner.globMatch(pattern: needle, name: item.name.lowercased())
            }
        }
        let sorted = engine.sortMode.sort(list)
        listCache.set(key, sorted)
        return sorted
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                if showPathBar { pathBar }
                List(filteredItems) { item in
                    SosliBrowserRow(item: item, engine: engine, onRenameTriggered: {
                        selectedItem = item; inputName = item.name; showRename = true
                    }, onDeleted: { reload() })
                    .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
                }
                .listStyle(.insetGrouped).background(Color.black).scrollContentBackground(.hidden)
                .refreshable { await reloadAsync() }
            }
            if internalLoading { ProgressView().tint(.white).scaleEffect(1.5) }
            if let zipProgress {
                VStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("PACKING ZIP — \(zipProgress) entries")
                        .font(.system(size: 10, design: .monospaced)).foregroundColor(.white)
                }
                .padding(20)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.85)))
            }
            if filteredItems.isEmpty && !internalLoading && !engine.lastListingDiagnostics.isEmpty {
                listingFailureOverlay
            } else if filteredItems.isEmpty && !internalLoading {
                emptyOverlay
            }
        }
        .navigationTitle(currentPath == "/" ? "Root" : (currentPath as NSString).lastPathComponent.prefix(16))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Filter folder...")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: { showScan = true }) {
                    Image(systemName: "magnifyingglass.circle").foregroundColor(.white)
                }
                Menu {
                    Section("SORT") {
                        Picker("Sort", selection: $engine.sortMode) {
                            ForEach(SosliSortMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.inline)
                    }
                    Divider()
                    Button(action: { withAnimation(.easeInOut(duration: 0.15)) {
                        showPathBar.toggle()
                        if showPathBar { pathInput = currentPath }
                    } }) {
                        Label(showPathBar ? "Hide Path Bar" : "Path Bar…", systemImage: "text.cursor")
                    }
                    Button(action: { engine.toggleBookmark(for: currentPath) }) {
                        Label(engine.bookmarks.contains(currentPath) ? "Remove Bookmark" : "Bookmark This Folder",
                              systemImage: engine.bookmarks.contains(currentPath) ? "bookmark.slash" : "bookmark")
                    }
                    Divider()
                    Button(action: { showScan = true }) {
                        Label("Quick Scan (recursive)", systemImage: "magnifyingglass.circle")
                    }
                    Divider()
                    Toggle(isOn: $engine.showHiddenFiles) {
                        Label(engine.showHiddenFiles ? "Hide Hidden Files" : "Show Hidden Files", systemImage: "eye")
                    }
                    Divider()
                    Menu {
                        ForEach(Self.quickBookmarks, id: \.path) { entry in
                            Button(entry.title + " — " + entry.path) { currentPath = entry.path; reload() }
                        }
                    } label: { Label("Quick Bookmarks", systemImage: "bookmark.square") }
                    Divider()
                    if engine.clipboardPath != nil {
                        Button(action: {
                            engine.paste(into: currentPath) { ok in
                                if ok { reload() }
                            }
                        }) {
                            Label("Paste", systemImage: "doc.on.clipboard")
                        }
                        Divider()
                    }
                    Button(action: { showCreateDir = true }) { Label("New Directory", systemImage: "folder.badge.plus") }
                    Button(action: { showCreateFile = true }) { Label("New File", systemImage: "doc.badge.plus") }
                    Button(action: { showSymlink = true }) { Label("New Symlink", systemImage: "link.badge.plus") }
                    Divider()
                    Button(action: exportFolderAsZip) {
                        Label("Export Folder as ZIP", systemImage: "archivebox")
                    }
                } label: { Image(systemName: "ellipsis.circle").foregroundColor(.white) }
            }
        }
        .sheet(isPresented: $showScan) {
            SosliScanView(engine: engine, startPath: currentPath) { newPath in
                currentPath = newPath
                reload()
            }
        }
        .sheet(item: $shareBox) { box in
            SosliShareSheet(url: box.url)
        }
        .onAppear {
            // Listing is deferred by one runloop turn: firing it synchronously
            // in onAppear makes fetchDirectory compete with the push animation
            // for the main thread, which is the visible hitch when opening a
            // folder. `didLoad` also prevents the onChange below from issuing a
            // second identical fetch immediately afterwards.
            guard !didLoad else { return }
            didLoad = true
            reload()
        }
        .onChange(of: currentPath) { oldValue, newValue in
            guard oldValue != newValue else { return }
            pathInput = newValue
            reload()
        }
        .alert(Text("New Directory"), isPresented: $showCreateDir) {
            TextField("Directory Name", text: $inputName)
            Button("Cancel", role: .cancel) { inputName = "" }
            Button("Create") { if engine.createDirectory(at: currentPath, name: inputName) { inputName = ""; reload() } }
        }
        .alert(Text("New File"), isPresented: $showCreateFile) {
            TextField("File Name", text: $inputName)
            Button("Cancel", role: .cancel) { inputName = "" }
            Button("Write") { if engine.createFile(at: currentPath, name: inputName, content: "") { inputName = ""; reload() } }
        }
        .alert(Text("Create Symlink"), isPresented: $showSymlink) {
            TextField("Link Name", text: $inputName)
            TextField("Target Path", text: $inputTarget)
            Button("Cancel", role: .cancel) { inputName = ""; inputTarget = "" }
            Button("Link") { if engine.createSymbolicLink(at: currentPath, linkName: inputName, pointingTo: inputTarget) { inputName = ""; inputTarget = ""; reload() } }
        }
        .alert(Text("Rename Node"), isPresented: $showRename) {
            TextField("New Name", text: $inputName)
            Button("Cancel", role: .cancel) { inputName = "" }
            Button("Migrate") { guard let sel = selectedItem else { return }; if engine.renameItem(at: sel.path, to: inputName) { inputName = ""; reload() } }
        }
        .alert(Text("Export"), isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - Path bar

    private var pathBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right.square")
                .font(.system(size: 11, weight: .ultraLight)).foregroundColor(.gray)
            TextField("absolute path", text: $pathInput)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white)
                .tint(.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { openTypedPath() }
            Button(action: openTypedPath) {
                Text("GO").font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.black)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.white))
            }
            Button(action: {
                let parent = (currentPath as NSString).deletingLastPathComponent
                if !parent.isEmpty, parent != currentPath { currentPath = parent }
            }) {
                Image(systemName: "arrow.up").font(.system(size: 11, weight: .medium)).foregroundColor(.white)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(red: 0.04, green: 0.04, blue: 0.06))
    }

    private func openTypedPath() {
        var target = pathInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        if !target.hasPrefix("/") { target = currentPath + "/" + target }
        while target.count > 1, target.hasSuffix("/") { target.removeLast() }
        // Resolve a symlink chain before navigating so the title and parent
        // buttons stay meaningful; cycles resolve to nil and are refused.
        var st: stat = stat()
        if Darwin.lstat(target, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            if let resolved = SosliSubBrowserView.resolveSymlink(target) { target = resolved }
        }
        currentPath = target
    }

    /// Resolves a symlink chain with a hop cap and an explicit cycle check.
    /// Returns the resolved path, or nil only for a genuine loop / over-long
    /// chain. A dangling link resolves to its (missing) target — the browser
    /// then shows an empty folder with an errno, which is the honest answer.
    static func resolveSymlink(_ path: String, maxHops: Int = 16) -> String? {
        var current = path
        var seen = Set<String>()
        for _ in 0..<maxHops {
            guard seen.insert(current).inserted else { return nil }
            var st: stat = stat()
            // lstat failing means the entry vanished or is unreadable: use the
            // path as-is instead of pretending the link is circular.
            guard Darwin.lstat(current, &st) == 0 else { return current }
            guard (st.st_mode & S_IFMT) == S_IFLNK else { return current }
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            let n = readlink(current, &buf, buf.count - 1)
            guard n > 0 else { return current }
            let target = String(cString: buf)
            current = target.hasPrefix("/")
                ? target
                : (current as NSString).deletingLastPathComponent + "/" + target
            // Normalise ".." and duplicate slashes without touching the FS.
            current = (current as NSString).standardizingPath
        }
        return nil
    }

    // MARK: - Overlays

    private var listingFailureOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 28, weight: .ultraLight)).foregroundColor(.orange)
            Text("LISTING FAILED — NO ACCESS")
                .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1).foregroundColor(.white)
            ForEach(engine.lastListingDiagnostics, id: \.self) { line in
                Text(line)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.gray)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
            }
            Text("MANUAL ENGINES (SLOW)")
                .font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(2)
                .foregroundColor(.gray).padding(.top, 6)
            HStack(spacing: 10) {
                manualButton("INODE", engine: .inode)
                manualButton("FTS", engine: .fts)
                manualButton("FTW", engine: .ftw)
            }
            Button(action: { reload() }) {
                Text("RETRY").font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1).foregroundColor(.white)
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .background(Capsule().stroke(Color.white.opacity(0.5)))
            }
        }
    }

    private var emptyOverlay: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder").font(.system(size: 28, weight: .ultraLight)).foregroundColor(.gray)
            Text("0 ENTRIES")
                .font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1)
                .foregroundColor(.white.opacity(0.6))
            if engine.lastListingErrno != 0 {
                Text("opendir errno: \(engine.lastListingErrno)")
                    .font(.system(size: 9, design: .monospaced)).foregroundColor(.orange)
            }
            Button(action: { reload() }) {
                Text("RETRY").font(.system(size: 11, weight: .semibold, design: .monospaced)).tracking(1).foregroundColor(.white)
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .background(Capsule().stroke(Color.white.opacity(0.5)))
            }
        }
    }

    // MARK: - Export

    private func exportFolderAsZip() {
        zipProgress = 0
        engine.exportDirectoryAsZip(at: currentPath, progress: { count in
            DispatchQueue.main.async { zipProgress = count }
        }) { url in
            zipProgress = nil
            guard let url else { alertMessage = "ZIP export failed — see the log."; return }
            shareBox = SosliShareBox(url)
        }
    }

    /// Manual engine button in the failure overlay — runs one slow engine
    /// (inode/fts/ftw) on demand and reloads the list with its result.
    /// The generic engines don't need path ownership: when no exploit claims
    /// the path, any compatible primitive serves as carrier.
    private func manualButton(_ title: String, engine requested: ListEngine) -> some View {
        Button(action: {
            internalLoading = true
            DispatchQueue.global(qos: .userInitiated).async {
                guard let exploit = engine.exploit(for: currentPath) ?? engine.compatibleExploits.first else {
                    DispatchQueue.main.async { internalLoading = false }
                    return
                }
                let lines = exploit.listDirectory(at: currentPath, maxInode: 350000, engine: requested)
                DispatchQueue.main.async {
                    engine.lastListingDiagnostics.append("\(requested.rawValue): \(lines.count) entries (manual)")
                    internalLoading = false
                    if !lines.isEmpty { reload() }
                }
            }
        }) {
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1)
                .foregroundColor(.white)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Capsule().stroke(Color.orange.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }

    func reload() {
        internalLoading = true
        let path = currentPath
        // One runloop turn of slack so the UI can finish its transition before
        // the (background) fetch starts hammering the filesystem.
        DispatchQueue.main.async {
            engine.fetchDirectory(at: path) { sortedItems in
                // Ignore a result that arrived after the user already navigated
                // away — otherwise a slow folder overwrites a fast one.
                guard self.currentPath == path else { return }
                self.items = sortedItems
                self.internalLoading = false
            }
        }
    }

    private func reloadAsync() async {
        let path = currentPath
        await withCheckedContinuation { continuation in
            engine.fetchDirectory(at: path) { sortedItems in
                if self.currentPath == path {
                    self.items = sortedItems
                    self.internalLoading = false
                }
                continuation.resume()
            }
        }
    }
}
struct SosliBrowserRow: View {
    let item: SosliFileItem
    @ObservedObject var engine: SosliEngine
    var onRenameTriggered: () -> Void
    var onDeleted: () -> Void
    @State private var showInfo = false
    @State private var shareBox: SosliShareBox?
    @State private var zipBusy = false
    @State private var exporting = false
    /// Access shown for this row. Starts as the listing-time value, then gets
    /// replaced by a fresh authoritative probe in `onAppear` — the same call the
    /// Info sheet makes. Without that refresh a row could keep a stale badge
    /// (e.g. after a chmod) and disagree with the sheet opened from it.
    @State private var liveAccess: SosliAccess?
    /// Sniffed on appear, not during listing — one header read per visible row.
    @State private var magic: FileMagicType?

    private var shownAccess: SosliAccess { liveAccess ?? item.access }

    /// True when a tap opens the folder browser rather than a file viewer.
    private var navigable: Bool { folderDestination != nil }

    private var resolvedMagic: FileMagicType {
        if let magic { return magic }
        if item.isDirectory || item.isSymlink || item.isLocked { return .data }
        return item.magic
    }

    private var iconName: String {
        if item.isLocked { return "lock" }
        if item.isSymlink { return "arrow.turn.up.right" }
        if item.isDirectory { return "folder" }
        let m = resolvedMagic
        return m == .data ? item.kind.symbol : m.symbol
    }

    private var rowTint: Color {
        if item.isLocked { return .orange.opacity(0.7) }
        if item.isSymlink { return .cyan.opacity(0.8) }
        return item.isDirectory ? .white : .white.opacity(0.75)
    }

    var body: some View {
        Group {
            if let destination = folderDestination {
                // Plain NavigationLink: a Button + navigationDestination(item:)
                // does not fire reliably inside List rows.
                NavigationLink(destination: SosliSubBrowserView(engine: engine, currentPath: destination)) {
                    content
                }
            } else {
                NavigationLink(destination: FileViewerRouter.destination(
                    engine: engine, path: item.path, knownMagic: resolvedMagic == .data ? nil : resolvedMagic)) {
                    content
                }
            }
        }
        .onAppear {
            sniffIfNeeded()
            refreshAccess()
        }
        .contextMenu {
            Button(action: { showInfo = true }) { HStack { Text("Info"); Image(systemName: "info.circle") } }
            Button(action: onRenameTriggered) { HStack { Text("Rename"); Image(systemName: "pencil") } }
            Button(action: { engine.copyToClipboard(item) }) { HStack { Text("Copy"); Image(systemName: "doc.on.doc") } }

            if !navigable {
                NavigationLink(destination: SosliTextEditorView(engine: engine, filePath: item.path)) {
                    HStack { Text("Edit as Text"); Image(systemName: "square.and.pencil") }
                }
            }

            if navigable {
                Button(action: packFolder) {
                    HStack { Text("Export Folder as ZIP"); Image(systemName: "archivebox") }
                }
            } else {
                // Not a ShareLink: constructing one calls shareURL(for:) during
                // body evaluation, which copied the whole file on the main
                // thread on every render. Export now runs on demand, in the
                // background, and shows the normal share sheet when ready.
                Button(action: prepareShare) {
                    HStack {
                        Text(exporting ? "Preparing…" : "Export / Share")
                        Image(systemName: exporting ? "hourglass" : "square.and.arrow.up")
                    }
                }
                .disabled(exporting)
                Button(action: { _ = engine.downloadToDocuments(for: item) }) {
                    HStack {
                        Text(SosliEngine.sqliteSidecars(for: item.path).isEmpty
                             ? "Download to Documents"
                             : "Download with WAL bundle")
                        Image(systemName: "arrow.down.circle")
                    }
                }
                if resolvedMagic.isSQLite || (item.name as NSString).pathExtension.lowercased() == "db" {
                    Button(action: { engine.exportSQLiteBundle(for: item) { url in
                        if let url { shareBox = SosliShareBox(url) }
                    } }) {
                        HStack { Text("Export DB + WAL (.zip)"); Image(systemName: "cylinder.split.1x2") }
                    }
                }
            }

            Button(role: .destructive, action: { if engine.removeItem(at: item.path) { onDeleted() } }) {
                HStack { Text("Delete"); Image(systemName: "trash") }
            }
        }
        .sheet(isPresented: $showInfo) { SosliFileInfoView(item: item) }
        .sheet(item: $shareBox) { box in
            SosliShareSheet(url: box.url)
        }
    }

    private var content: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.system(size: 14, weight: .ultraLight))
                .foregroundColor(rowTint)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 14, weight: .light, design: .serif))
                        .foregroundColor(item.isLocked ? .white.opacity(0.4) : .white)
                        .lineLimit(1).truncationMode(.middle)
                    if item.isLocked {
                        Text("LOCKED")
                            .font(.system(size: 7, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Color.orange.opacity(0.12))
                            .cornerRadius(2)
                    }
                    if item.isSymlink {
                        Text("LINK")
                            .font(.system(size: 7, weight: .bold, design: .monospaced))
                            .foregroundColor(.cyan)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Color.cyan.opacity(0.12))
                            .cornerRadius(2)
                    }
                }
                if let target = item.linkTarget {
                    Text("→ " + target)
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundColor(.cyan.opacity(0.6))
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(detailLine)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(item.isLocked ? .orange.opacity(0.6) : .gray)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            permissionBadge
        }
        .padding(.vertical, 4)
        .opacity(zipBusy ? 0.4 : 1)
    }

    /// Access badge with the mode it came from, e.g. "RW" over "644".
    /// The colour describes *effective* access, not the on-disk owner bits:
    /// green = writable, grey = read-only, orange = nothing at all.
    private var permissionBadge: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(shownAccess.badge)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(badgeTint)
            if !item.octalMode.isEmpty {
                Text(item.octalMode)
                    .font(.system(size: 7, design: .monospaced))
                    .foregroundColor(.gray.opacity(0.7))
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Color.white.opacity(0.04)).cornerRadius(2)
    }

    private var badgeTint: Color {
        if item.isLocked || shownAccess == .none { return .orange }
        if shownAccess == .unknown { return .gray }
        return shownAccess.isWritable ? .green : .gray
    }

    /// Metadata line using the type sniffed for this row (listing leaves the
    /// model's own value as `.data` on purpose — no head reads in the walk).
    private var detailLine: String { item.detailLine(magic: resolvedMagic) }

    /// Where a tap on a folder row should land. nil = not a folder at all.
    /// Resolution happens once, here, so the "is this a folder?" decision and
    /// the destination can never disagree (the old bug: a symlink counted as
    /// navigable but the tap fell through to the file viewer).
    private var folderDestination: String? {
        if item.isDirectory { return item.path }
        guard item.isSymlink else { return nil }
        var target: stat = stat()
        guard fstatat(AT_FDCWD, item.path, &target, 0) == 0,
              (target.st_mode & S_IFMT) == S_IFDIR else { return nil }
        // Real target when it resolves; the link path itself on a cycle, where
        // the browser shows the loop instead of silently refusing the tap.
        return SosliSubBrowserView.resolveSymlink(item.path) ?? item.path
    }

    /// Re-probes effective access off-main, with the exact call the Info sheet
    /// uses. Cheap (three syscalls) and keeps the row honest if the file's
    /// permissions changed since the folder was listed.
    private func refreshAccess() {
        let path = item.path
        DispatchQueue.global(qos: .utility).async {
            let probed = SosliAccess.probe(path: path)
            DispatchQueue.main.async {
                if probed != item.access { liveAccess = probed }
            }
        }
    }

    private func sniffIfNeeded() {
        guard magic == nil, !item.isDirectory, !item.isSymlink, !item.isLocked else { return }
        let path = item.path
        DispatchQueue.global(qos: .utility).async {
            let detected = FileMagic.detect(path: path)
            DispatchQueue.main.async { if magic == nil { magic = detected } }
        }
    }

    private func packFolder() {
        zipBusy = true
        engine.exportDirectoryAsZip(at: item.path) { url in
            DispatchQueue.main.async {
                zipBusy = false
                if let url { shareBox = SosliShareBox(url) }
            }
        }
    }

    /// Streams the file into tmp on a background queue, then shows the share
    /// sheet. Runs only when the user asks for it — never during rendering.
    private func prepareShare() {
        exporting = true
        let item = self.item
        DispatchQueue.global(qos: .userInitiated).async {
            let url = engine.stageForSharing(item)
            DispatchQueue.main.async {
                exporting = false
                shareBox = SosliShareBox(url)
            }
        }
    }
}

/// Identifiable wrapper so an optional URL can drive `.sheet(item:)`.
struct SosliShareBox: Identifiable {
    let id = UUID()
    let url: URL
    init(_ url: URL) { self.url = url }
}

/// Minimal export sheet: file name, size and the system share sheet.
struct SosliShareSheet: View {
    let url: URL
    @Environment(\.dismiss) var dismiss

    private var sizeLabel: String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        if let size = attrs?[.size] as? NSNumber {
            return ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)
        }
        return "—"
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 18) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 40, weight: .ultraLight)).foregroundColor(.white.opacity(0.7))
                    Text(url.lastPathComponent)
                        .font(.system(size: 13, weight: .light, design: .monospaced))
                        .foregroundColor(.white).multilineTextAlignment(.center)
                    Text(sizeLabel)
                        .font(.system(size: 10, design: .monospaced)).foregroundColor(.gray)
                    ShareLink(item: url) {
                        Text("SHARE / SAVE")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced)).tracking(1.5)
                            .foregroundColor(.black)
                            .padding(.horizontal, 24).padding(.vertical, 12)
                            .background(Capsule().fill(Color.white))
                    }
                    Text("Saved in the app's Documents folder.")
                        .font(.system(size: 9, design: .monospaced)).foregroundColor(.gray.opacity(0.7))
                }
                .padding(24)
            }
            .navigationTitle("EXPORT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.6))
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
        .navigationViewStyle(.stack)
    }
}

struct MoreSettingsView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var engine: SosliEngine

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack {
                Circle().fill(Color.white.opacity(0.03)).frame(width: 350, height: 350).blur(radius: 80).offset(x: 80, y: -100)
                Spacer()
                Circle().fill(Color.white.opacity(0.01)).frame(width: 300, height: 300).blur(radius: 60).offset(x: -80, y: 100)
            }.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Text("VECTOR SYSTEM CONFIG").font(.system(size: 13, weight: .light, design: .monospaced)).tracking(4).foregroundColor(.white)
                    Spacer()
                    Button(action: { dismiss() }) {
                        Text("CLOSE").font(.system(size: 11, weight: .medium, design: .monospaced)).tracking(2).foregroundColor(.white.opacity(0.6))
                            .padding(.horizontal, 12).padding(.vertical, 6).background(Color.white.opacity(0.05))
                    }
                }.padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 20)

                ScrollView {
                    VStack(spacing: 28) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("PRIMITIVE VECTOR").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundColor(.gray).tracking(2).padding(.horizontal, 4)
                            VStack(spacing: 12) {
                                HStack {
                                    Text("Primitive").font(.system(size: 13, weight: .light)).foregroundColor(.white.opacity(0.7))
                                    Spacer()
                                    // View-only: shows each module's config. All compatible
                                    // exploits run on execute(), so this stays enabled always.
                                    Picker("", selection: $engine.selectedIndex) {
                                        ForEach(0..<engine.registry.count, id: \.self) { index in Text(engine.registry[index].name.uppercased()).tag(index) }
                                    }.pickerStyle(.menu).tint(.white)
                                }
                                Divider().background(Color.white.opacity(0.05))
                                HStack {
                                    Text("Vector Node").font(.system(size: 13, weight: .light)).foregroundColor(.white.opacity(0.7))
                                    Spacer()
                                    Text(engine.current.vector).font(.system(size: 11, design: .monospaced)).foregroundColor(.gray)
                                }
                            }.padding(16).background(Color.white.opacity(0.02)).overlay(RoundedRectangle(cornerRadius: 1).stroke(Color.white.opacity(0.04), lineWidth: 0.5))
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("LISTING ENGINE (ALL PATHS)").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundColor(.gray).tracking(2).padding(.horizontal, 4)
                            VStack(spacing: 12) {
                                HStack {
                                    Text("Backend").font(.system(size: 13, weight: .light)).foregroundColor(.white.opacity(0.7))
                                    Spacer()
                                    Picker("", selection: $engine.listEngine) {
                                        // inode/fts/ftw are manual-only engines
                                        // (overlay buttons) — not offered here.
                                        let manualOnly: [ListEngine] = [.inode, .fts, .ftw]
                                        ForEach(ListEngine.allCases.filter { !manualOnly.contains($0) }) { engineCase in
                                            Text(engineCase.rawValue.uppercased()).tag(engineCase)
                                        }
                                    }.pickerStyle(.menu).tint(.white)
                                }
                                Divider().background(Color.white.opacity(0.05))
                                HStack {
                                    Text("Supported by current").font(.system(size: 13, weight: .light)).foregroundColor(.white.opacity(0.7))
                                    Spacer()
                                    // inode/fts/ftw are manual-only — hidden here too.
                                    let manualOnly: [ListEngine] = [.inode, .fts, .ftw]
                                    Text(engine.current.supportedEngines.filter { !manualOnly.contains($0) }.map { $0.rawValue }.joined(separator: ", "))
                                        .font(.system(size: 10, design: .monospaced)).foregroundColor(.gray)
                                }
                                if engine.listEngine != .auto && !engine.current.supportedEngines.contains(engine.listEngine) {
                                    Text("Selected engine not supported by \(engine.current.name) — falls back to native listing.")
                                        .font(.system(size: 9, design: .monospaced)).foregroundColor(.orange.opacity(0.7))
                                }
                                if let blocked = engine.current.blockedEntry() {
                                    Text("BLOCKED on iOS \(UIDevice.current.systemVersion): \(blocked.reason ?? "known broken")")
                                        .font(.system(size: 9, design: .monospaced)).foregroundColor(.red.opacity(0.8))
                                }
                            }.padding(16).background(Color.white.opacity(0.02)).overlay(RoundedRectangle(cornerRadius: 1).stroke(Color.white.opacity(0.04), lineWidth: 0.5))
                        }

                        // Known-broken builds per module — readable without
                        // digging into the source.
                        if !engine.current.blockedVersions.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("BLOCKED VERSIONS").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundColor(.gray).tracking(2).padding(.horizontal, 4)
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(engine.current.blockedVersions, id: \.version) { entry in
                                        HStack(spacing: 10) {
                                            Image(systemName: "nosign").font(.system(size: 10)).foregroundColor(.red.opacity(0.7))
                                            Text("iOS \(entry.version)").font(.system(size: 12, design: .monospaced)).foregroundColor(.white.opacity(0.7))
                                            Spacer()
                                            if entry.matches(UIDevice.current.systemVersion) {
                                                Text("THIS DEVICE").font(.system(size: 8, weight: .semibold, design: .monospaced)).foregroundColor(.red.opacity(0.8))
                                            }
                                        }
                                        if let reason = entry.reason {
                                            Text(reason).font(.system(size: 9, design: .monospaced)).foregroundColor(.gray).padding(.leading, 20)
                                        }
                                    }
                                }.padding(16).background(Color.white.opacity(0.02)).overlay(RoundedRectangle(cornerRadius: 1).stroke(Color.white.opacity(0.04), lineWidth: 0.5))
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("TARGET VECTORS (MAPPED)").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundColor(.gray).tracking(2).padding(.horizontal, 4)
                            VStack(spacing: 12) {
                                ForEach(engine.current.vectors, id: \.path) { vector in
                                    HStack(spacing: 12) {
                                        Image(systemName: "link").font(.system(size: 10)).foregroundColor(vector.isAvailable(for: UIDevice.current.systemVersion) ? .green : .red.opacity(0.4))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(vector.path).font(.system(size: 12, design: .monospaced)).foregroundColor(vector.isAvailable(for: UIDevice.current.systemVersion) ? .white.opacity(0.7) : .white.opacity(0.2)).lineLimit(1).truncationMode(.middle)
                                            if !vector.isAvailable(for: UIDevice.current.systemVersion) { Text("Requires iOS \(vector.minVersion ?? "")+").font(.system(size: 8, design: .monospaced)).foregroundColor(.red.opacity(0.5)) }
                                        }
                                        Spacer()
                                    }
                                    if vector != engine.current.vectors.last { Divider().background(Color.white.opacity(0.03)) }
                                }
                            }.padding(16).background(Color.white.opacity(0.02)).overlay(RoundedRectangle(cornerRadius: 1).stroke(Color.white.opacity(0.04), lineWidth: 0.5))
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("SYSTEM INTERACTION").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundColor(.gray).tracking(2).padding(.horizontal, 4)
                            VStack(spacing: 12) {
                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                                    engine.notifySpringBoardSettings()
                                }) {
                                    Text("NOTIFY ALL (RELOAD SETTINGS)")
                                        .font(.system(size: 12, weight: .medium, design: .monospaced)).tracking(2)
                                        .foregroundColor(.cyan)
                                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                                        .background(Color.cyan.opacity(0.05))
                                        .overlay(RoundedRectangle(cornerRadius: 1).stroke(Color.cyan.opacity(0.3), lineWidth: 0.5))
                                }

                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                                    engine.triggerRespring()
                                }) {
                                    Text("RESTART SPRINGBOARD (RESPRING)")
                                        .font(.system(size: 12, weight: .medium, design: .monospaced)).tracking(2)
                                        .foregroundColor(.orange)
                                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                                        .background(Color.orange.opacity(0.05))
                                        .overlay(RoundedRectangle(cornerRadius: 1).stroke(Color.orange.opacity(0.3), lineWidth: 0.5))
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("LOGSTREAM").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundColor(.gray).tracking(2).padding(.horizontal, 4)
                            ScrollView { Text(engine.log).font(.system(size: 10, design: .monospaced)).foregroundColor(.white.opacity(0.6)).frame(maxWidth: .infinity, alignment: .leading) }
                            .padding(14).frame(height: 120).background(Color.white.opacity(0.01)).overlay(RoundedRectangle(cornerRadius: 1).stroke(Color.white.opacity(0.04), lineWidth: 0.5))
                        }
                    }.padding(.horizontal, 24).padding(.bottom, 30)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
