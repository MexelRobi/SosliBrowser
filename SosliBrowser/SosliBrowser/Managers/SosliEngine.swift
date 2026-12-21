import SwiftUI
import Darwin
import Combine

struct SosliFileItem: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let permissions: String
}

class SosliEngine: ObservableObject {
    @Published var registry: [ExploitPrimitive] = []
    @Published var selectedIndex: Int = 0 { didSet { checkCurrentCompatibility() } }
    @Published var activeHandles: [String: Int64] = [:]
    @Published var log: String = "SosliEngine online."
    @Published var compatible: Bool = false
    @Published var discoveredContainers: [String] = []
    @Published var isLoading: Bool = false
    @Published var bookmarks: [String] = (UserDefaults.standard.stringArray(forKey: "sosli_bookmarks") ?? []) {
        didSet { UserDefaults.standard.set(bookmarks, forKey: "sosli_bookmarks") }
    }
    @Published var exportURL: URL?
    
    var current: ExploitPrimitive { registry[selectedIndex] }
    var hasActiveExploit: Bool { !activeHandles.isEmpty }
    
    var activeRoots: [String] {
        let currentOS = UIDevice.current.systemVersion
        let baseTrees = current.vectors.filter { $0.isAvailable(for: currentOS) }.map { $0.path }
        return baseTrees.filter { base in
            discoveredContainers.contains { $0.hasPrefix(base) }
        }
    }
    
    init() {
        registry.append(BadQueryPrimitive())
        checkCurrentCompatibility()
    }
    
    func checkCurrentCompatibility() {
        self.compatible = current.isCompatible()
    }
    
    func execute() {
        guard activeHandles.isEmpty else { return }
        isLoading = true
        
        DispatchQueue.global(qos: .userInitiated).async {
            var tempLog = ""
            let handles = self.current.run(log: &tempLog)
            var localContainers: [String] = []
            let currentOS = UIDevice.current.systemVersion
            
            for vectorPath in self.current.vectors {
                guard vectorPath.isAvailable(for: currentOS) else { continue }
                let rawList = vectorPath.path.withCString { cString -> UnsafeMutablePointer<Int8>? in
                    return bad_query_list(UnsafeMutablePointer<Int8>(mutating: cString), 500000)
                }
                if let validList = rawList {
                    let paths = String(cString: validList).components(separatedBy: "\n")
                    localContainers.append(contentsOf: paths.filter { !$0.isEmpty })
                }
            }
            
            DispatchQueue.main.async {
                self.log.append(tempLog)
                self.activeHandles = handles
                self.discoveredContainers = localContainers
                self.isLoading = false
            }
        }
    }
    
    func requestJITToken(for filePath: String) -> Int64 {
        if let existing = activeHandles[filePath] { return existing }
        let handle = current.runJIT(for: filePath)
        if handle >= 0 {
            DispatchQueue.main.async { self.activeHandles[filePath] = handle }
        }
        return handle
    }
    
    func fetchDirectory(at path: String, completion: @escaping ([SosliFileItem]) -> Void) {
        let currentOS = UIDevice.current.systemVersion
        let requiresExploit = current.vectors.filter { $0.isAvailable(for: currentOS) }.contains { vector in
            path.hasPrefix(vector.path)
        }
        
        DispatchQueue.global(qos: .userInteractive).async {
            var results: [SosliFileItem] = []
            let fm = FileManager.default
            let rawList = path.withCString { cString -> UnsafeMutablePointer<Int8>? in
                return bad_query_list(UnsafeMutablePointer<Int8>(mutating: cString), 350000)
            }
            
            if let validList = rawList {
                let foundLines = String(cString: validList).components(separatedBy: "\n")
                for fullPath in foundLines where !fullPath.isEmpty {
                    let name = (fullPath as NSString).lastPathComponent
                    guard !name.isEmpty else { continue }
                    var isDir: ObjCBool = false
                    fm.fileExists(atPath: fullPath, isDirectory: &isDir)
                    
                    var size: Int64 = 0
                    if !isDir.boolValue {
                        let _ = self.requestJITToken(for: fullPath)
                        let fd = open(fullPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                        if fd >= 0 {
                            let seekSize = lseek(fd, 0, SEEK_END)
                            if seekSize >= 0 { size = Int64(seekSize) }
                            close(fd)
                        }
                    }
                    let isWritable = fm.isWritableFile(atPath: fullPath)
                    results.append(SosliFileItem(name: name, path: fullPath, isDirectory: isDir.boolValue, size: size, permissions: isWritable ? "RW" : "R"))
                }
            }
            
            if results.isEmpty && !requiresExploit {
                if let files = try? fm.contentsOfDirectory(atPath: path) {
                    for name in files {
                        let fullPath = (path as NSString).appendingPathComponent(name)
                        var isDir: ObjCBool = false
                        fm.fileExists(atPath: fullPath, isDirectory: &isDir)
                        
                        let _ = self.requestJITToken(for: fullPath)
                        var size: Int64 = 0
                        let fd = open(fullPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                        if fd >= 0 {
                            let seekSize = lseek(fd, 0, SEEK_END)
                            if seekSize >= 0 { size = Int64(seekSize) }
                            close(fd)
                        }
                        let isWritable = fm.isWritableFile(atPath: fullPath)
                        results.append(SosliFileItem(name: name, path: fullPath, isDirectory: isDir.boolValue, size: size, permissions: isWritable ? "RW" : "R"))
                    }
                }
            }
            let sorted = results.sorted { $0.isDirectory && !$1.isDirectory }
            DispatchQueue.main.async { completion(sorted) }
        }
    }
    
    // Globale rekursive iPhone-Tiefensuche über Inodes im Hintergrund-Thread
    func deepSearchFiles(query: String, completion: @escaping ([SosliFileItem]) -> Void) {
        guard !query.isEmpty else { completion([]); return }
        DispatchQueue.global(qos: .userInteractive).async {
            var searchResults: [SosliFileItem] = []
            let fm = FileManager.default
            
            // Scanne parallel alle freigeschalteten Basispfade ab
            for root in self.discoveredContainers {
                let rawList = root.withCString { cString -> UnsafeMutablePointer<Int8>? in
                    return bad_query_list(UnsafeMutablePointer<Int8>(mutating: cString), 150000)
                }
                if let validList = rawList {
                    let lines = String(cString: validList).components(separatedBy: "\n")
                    for subPath in lines where !subPath.isEmpty {
                        let name = (subPath as NSString).lastPathComponent
                        if name.lowercased().contains(query.lowercased()) {
                            var isDir: ObjCBool = false
                            fm.fileExists(atPath: subPath, isDirectory: &isDir)
                            let isWritable = fm.isWritableFile(atPath: subPath)
                            searchResults.append(SosliFileItem(name: name, path: subPath, isDirectory: isDir.boolValue, size: 0, permissions: isWritable ? "RW" : "R"))
                        }
                    }
                }
            }
            DispatchQueue.main.async { completion(searchResults) }
        }
    }
    
    func triggerRespring() {
        print("[SosliEngine] Restarting RenderServer...")
        // Hier kannst du deinen eigenen C-Code einbinden, falls du eine Methode
        // in deiner bad_query.c deklariert hast, die über lsd oder containermanagerd
        // ein LaunchDaemon-Signal absetzt.
    }

    
    func toggleBookmark(for path: String) {
        if bookmarks.contains(path) { bookmarks.removeAll(where: { $0 == path }) } else { bookmarks.append(path) }
    }
    func removeItem(at path: String) -> Bool { try? FileManager.default.removeItem(atPath: path); return true }
    func renameItem(at oldPath: String, to newName: String) -> Bool {
        let dest = (oldPath as NSString).deletingLastPathComponent + "/" + newName
        try? FileManager.default.moveItem(atPath: oldPath, toPath: dest); return true
    }
    func createDirectory(at basePath: String, name: String) -> Bool {
        try? FileManager.default.createDirectory(atPath: basePath + "/" + name, withIntermediateDirectories: true); return true
    }
    func createFile(at basePath: String, name: String, content: String) -> Bool {
        return FileManager.default.createFile(atPath: basePath + "/" + name, contents: content.data(using: .utf8), attributes: nil)
    }
    func createSymbolicLink(at basePath: String, linkName: String, pointingTo targetPath: String) -> Bool {
        return symlink(targetPath, basePath + "/" + linkName) == 0
    }
    func prepareExport(for item: SosliFileItem) {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(item.name)
        try? FileManager.default.removeItem(at: tempURL)
        if let data = FileManager.default.contents(atPath: item.path) {
            try? data.write(to: tempURL)
            DispatchQueue.main.async { self.exportURL = tempURL }
        }
    }
    func purge() {} // Deaktiviert: Engine bleibt permanent offen!
}
