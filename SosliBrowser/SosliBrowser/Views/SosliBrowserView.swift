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
            if newValue.count > 2 {
                isSearchingGlobal = true
                engine.deepSearchFiles(query: newValue) { results in self.globalResults = results }
            } else {
                isSearchingGlobal = false
                globalResults.removeAll()
            }
        }
        .navigationTitle((currentPath as NSString).lastPathComponent)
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

    private var filteredItems: [SosliFileItem] {
        var list = items
        if !engine.showHiddenFiles {
            list = list.filter { !$0.name.hasPrefix(".") }
        }
        if searchText.isEmpty { return list }
        return list.filter { $0.name.lowercased().contains(searchText.lowercased()) }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            List(filteredItems) { item in
                SosliBrowserRow(item: item, engine: engine, onRenameTriggered: {
                    selectedItem = item; inputName = item.name; showRename = true
                }, onDeleted: { reload() })
                .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
            }
            .listStyle(.insetGrouped).background(Color.black).scrollContentBackground(.hidden)
            if internalLoading { ProgressView().tint(.white).scaleEffect(1.5) }
            if filteredItems.isEmpty && !internalLoading && !engine.lastListingDiagnostics.isEmpty {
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
            } else if filteredItems.isEmpty && !internalLoading {
                // Never a fully blank screen: opendir succeeded (errno 0) but
                // nothing is inside — say so explicitly.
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
        }
        .navigationTitle(currentPath == "/" ? "Root" : (currentPath as NSString).lastPathComponent.prefix(16))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search folder...")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: { engine.toggleBookmark(for: currentPath) }) {
                    Image(systemName: engine.bookmarks.contains(currentPath) ? "bookmark.fill" : "bookmark").foregroundColor(.white)
                }
                Menu {
                    Toggle(isOn: $engine.showHiddenFiles) {
                        Label(engine.showHiddenFiles ? "Hide Hidden Files" : "Show Hidden Files", systemImage: "eye")
                    }
                    Divider()
                    if engine.clipboardPath != nil {
                        Button(action: { if engine.paste(into: currentPath) { reload() } }) {
                            Label("Paste", systemImage: "doc.on.clipboard")
                        }
                        Divider()
                    }
                    Button(action: { showCreateDir = true }) { Label("New Directory", systemImage: "folder.badge.plus") }
                    Button(action: { showCreateFile = true }) { Label("New File", systemImage: "doc.badge.plus") }
                    Button(action: { showSymlink = true }) { Label("New Symlink", systemImage: "link.badge.plus") }
                } label: { Image(systemName: "ellipsis.circle").foregroundColor(.white) }
            }
        }
        .onAppear { reload() }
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
        engine.fetchDirectory(at: currentPath) { sortedItems in self.items = sortedItems; self.internalLoading = false }
    }
}
struct SosliBrowserRow: View {
    let item: SosliFileItem
    @ObservedObject var engine: SosliEngine
    var onRenameTriggered: () -> Void
    var onDeleted: () -> Void
    @State private var showInfo = false

    var body: some View {
        Group {
            if item.isDirectory {
                NavigationLink(destination: SosliSubBrowserView(engine: engine, currentPath: item.path)) {
                    HStack(spacing: 14) {
                        Image(systemName: "folder").font(.system(size: 14, weight: .ultraLight)).foregroundColor(.white)
                        Text(item.name).font(.system(size: 14, weight: .light, design: .serif)).foregroundColor(.white)
                        Spacer()
                        Text(item.permissions).font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(item.permissions == "RW" ? .red : .green)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Color.white.opacity(0.04)).cornerRadius(2)
                    }.padding(.vertical, 4)
                }
            } else {
                NavigationLink(destination: FileViewerRouter.destination(engine: engine, path: item.path)) {
                    HStack(spacing: 14) {
                        Image(systemName: item.name.hasSuffix(".plist") ? "doc.badge.gearshape" : (item.name.hasSuffix(".sqlite") || item.name.hasSuffix(".db") ? "cylinder.split.1x2" : "doc"))
                            .font(.system(size: 14, weight: .ultraLight)).foregroundColor(.gray)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.system(size: 14, weight: .light, design: .serif)).foregroundColor(.white.opacity(0.8))
                            Text(item.size == 0 ? "size locked" : "\(item.size) b").font(.system(size: 9, design: .monospaced))
                                .foregroundColor(item.size == 0 ? .orange.opacity(0.6) : .gray)
                        }
                        Spacer()
                        Text(item.permissions).font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(item.permissions == "RW" ? .red : .green)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Color.white.opacity(0.04)).cornerRadius(2)
                    }.padding(.vertical, 4)
                }
            }
        }
        .contextMenu {
            Button(action: { showInfo = true }) { HStack { Text("Info"); Image(systemName: "info.circle") } }
            Button(action: { onRenameTriggered() }) { HStack { Text("Rename"); Image(systemName: "pencil") } }
            Button(action: { engine.copyToClipboard(item) }) { HStack { Text("Copy"); Image(systemName: "doc.on.doc") } }
            if !item.isDirectory {
                ShareLink(item: Self.shareURL(for: item)) {
                    HStack { Text("Export / Share"); Image(systemName: "square.and.arrow.up") }
                }
                Button(action: { _ = engine.downloadToDocuments(for: item) }) {
                    HStack { Text("Download to Documents"); Image(systemName: "arrow.down.circle") }
                }
            }
            Button(role: .destructive, action: { if engine.removeItem(at: item.path) { onDeleted() } }) { HStack { Text("Delete"); Image(systemName: "trash") } }
        }
        .sheet(isPresented: $showInfo) {
            SosliFileInfoView(item: item)
        }
    }

    /// Copies the file into tmp so it can be shared (originals may be
    /// unreadable to share-sheet receivers or live on protected paths).
    private static func shareURL(for item: SosliFileItem) -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(item.name)
        try? FileManager.default.removeItem(at: tmp)
        if let data = FileManager.default.contents(atPath: item.path) {
            try? data.write(to: tmp, options: .atomic)
            return tmp
        }
        // Fallback: share the path itself (works for readable files)
        return URL(fileURLWithPath: item.path)
    }
}

struct SosliTextEditorView: View {
    @ObservedObject var engine: SosliEngine
    let filePath: String
    @State private var fileContent: String = ""
    @State private var isBinaryPlist = false
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $fileContent)
                .font(.system(size: 11, weight: .light, design: .monospaced)).foregroundColor(.white)
                .tint(.white)
                .scrollContentBackground(.hidden).background(Color(red: 0.03, green: 0.03, blue: 0.05)).padding(10)

        }
        .background(Color.black)
        .navigationTitle((filePath as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if let url = engine.exportURL {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.foregroundColor(.white)
                }
                Button(action: {
                    let item = SosliFileItem(name: (filePath as NSString).lastPathComponent, path: filePath, isDirectory: false, size: 0, permissions: "R")
                    _ = engine.downloadToDocuments(for: item)
                }) {
                    Image(systemName: "arrow.down.circle").foregroundColor(.white)
                }
                Button("SAVE") {
                    var writeOK = false
                    if isBinaryPlist, let xmlData = fileContent.data(using: .utf8) {
                        if let plistObj = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil),
                           let binaryData = try? PropertyListSerialization.data(fromPropertyList: plistObj, format: .binary, options: 0) {
                            writeOK = (try? binaryData.write(to: URL(fileURLWithPath: filePath), options: .atomic)) != nil
                        }
                    } else {
                        writeOK = (try? fileContent.write(to: URL(fileURLWithPath: filePath), atomically: true, encoding: .utf8)) != nil
                    }

                    // After a direct write into a Preferences plist, force cfprefsd
                    // to reload that domain from disk (proven to work: sync=true).
                    if writeOK, filePath.contains("/Library/Preferences/") {
                        let domain = (filePath as NSString).lastPathComponent
                            .replacingOccurrences(of: ".plist", with: "")
                        let synced = CFPreferencesAppSynchronize(domain as CFString)
                        engine.log.append("\n[Editor] Direct write to \(domain).plist — cfprefsd sync: \(synced)")
                    }

                    dismiss()
                }
                .font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundColor(.green)
            }
        }
        .onAppear {
            let actualEngine = engine
            // Escape handshake off the main thread — this can block noticeably.
            actualEngine.requestJITTokenAsync(for: filePath) { _ in }

            let fd = open(filePath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            if fd >= 0 {
                let size = lseek(fd, 0, SEEK_END)
                if size > 0 {
                    lseek(fd, 0, SEEK_SET)
                    let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: Int(size) + 1)
                    let readBytes = read(fd, buffer, Int(size))
                    if readBytes >= 0 {
                        buffer[readBytes] = 0
                        let rawStr = String(cString: buffer)
                        if rawStr.hasPrefix("bplist") {
                            isBinaryPlist = true
                            if let data = FileManager.default.contents(atPath: filePath),
                               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                               let xmlData = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                                fileContent = String(data: xmlData, encoding: .utf8) ?? rawStr
                            } else { fileContent = rawStr }
                        } else { fileContent = rawStr }
                    }
                    buffer.deallocate()
                }
                close(fd)
            }
            if fileContent.isEmpty {
                if let content = try? String(contentsOfFile: filePath, encoding: .utf8) { fileContent = content }
                else { fileContent = "[Binary Stream Asset / DB Node / Encrypted Schema Block]" }
            }
            engine.prepareExport(for: SosliFileItem(name: (filePath as NSString).lastPathComponent, path: filePath, isDirectory: false, size: 0, permissions: "R"))
        }
        .onDisappear { engine.exportURL = nil }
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
                            }.padding(16).background(Color.white.opacity(0.02)).overlay(RoundedRectangle(cornerRadius: 1).stroke(Color.white.opacity(0.04), lineWidth: 0.5))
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
