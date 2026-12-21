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
    
    /// Alle aktuell kompatiblen Module (die tatsächlich laufen dürfen/dürften).
    var compatibleExploits: [ExploitPrimitive] { registry.filter { $0.isCompatible() } }
    
    /// Aggregierte Roots über ALLE kompatiblen Exploits (nicht nur das gewählte Modul).
    var activeRoots: [String] {
        let currentOS = UIDevice.current.systemVersion
        var roots: [String] = []
        for exploit in compatibleExploits {
            for vector in exploit.availableVectors(for: currentOS) where discoveredContainers.contains(where: { $0.hasPrefix(vector.path) }) {
                if !roots.contains(vector.path) { roots.append(vector.path) }
            }
        }
        return roots
    }
    
    init() {
        registry = ExploitRegistry.all()
        if selectedIndex >= registry.count { selectedIndex = 0 }
        checkCurrentCompatibility()
    }
    
    func checkCurrentCompatibility() {
        self.compatible = current.isCompatible()
    }
    
    // MARK: - Pfad-Routing
    
    /// Welcher Exploit ist für diesen Pfad verantwortlich?
    func exploit(for path: String) -> ExploitPrimitive? {
        let currentOS = UIDevice.current.systemVersion
        return compatibleExploits.first { exploit in
            exploit.availableVectors(for: currentOS).contains { path.hasPrefix($0.path) }
        }
    }
    
    // MARK: - Ausführung
    
    /// Führt ALLE kompatiblen Exploits aus, damit jeder seinen Pfad-Scope offen hält.
    func execute() {
        guard activeHandles.isEmpty else { return }
        let targets = compatibleExploits
        guard !targets.isEmpty else {
            log.append("\n[SosliEngine] No compatible primitive for iOS \(UIDevice.current.systemVersion).")
            return
        }
        isLoading = true
        
        DispatchQueue.global(qos: .userInitiated).async {
            var tempLog = ""
            var mergedHandles: [String: Int64] = [:]
            var localContainers: [String] = []
            let currentOS = UIDevice.current.systemVersion
            
            for exploit in targets {
                tempLog.append("\n=== \(exploit.name.uppercased()) ===")
                let handles = exploit.run(log: &tempLog)
                for (path, handle) in handles where mergedHandles[path] == nil {
                    mergedHandles[path] = handle
                }
                for vector in exploit.availableVectors(for: currentOS) {
                    let entries = exploit.listDirectory(at: vector.path, maxInode: 500000)
                    for entry in entries where !localContainers.contains(entry) {
                        localContainers.append(entry)
                    }
                }
            }
            
            DispatchQueue.main.async {
                self.log.append(tempLog)
                self.activeHandles = mergedHandles
                self.discoveredContainers = localContainers
                self.isLoading = false
            }
        }
    }
    
    /// JIT-Handle über den für den Pfad zuständigen Exploit anfordern.
    func requestJITToken(for filePath: String) -> Int64 {
        if let existing = activeHandles[filePath] { return existing }
        guard let exploit = exploit(for: filePath) else { return -1 }
        let handle = exploit.runJIT(for: filePath)
        if handle >= 0 {
            DispatchQueue.main.async { self.activeHandles[filePath] = handle }
        }
        return handle
    }
    
    func fetchDirectory(at path: String, completion: @escaping ([SosliFileItem]) -> Void) {
        let responsible = exploit(for: path)
        
        DispatchQueue.global(qos: .userInteractive).async {
            var results: [SosliFileItem] = []
            let fm = FileManager.default
            
            // Exploit-gestütztes Listing, wenn ein Modul diesen Pfad verantwortet
            if let exploit = responsible {
                let foundLines = exploit.listDirectory(at: path, maxInode: 350000)
                for fullPath in foundLines {
                    let name = (fullPath as NSString).lastPathComponent
                    guard !name.isEmpty else { continue }
                    var isDir: ObjCBool = false
                    fm.fileExists(atPath: fullPath, isDirectory: &isDir)
                    
                    var size: Int64 = 0
                    if !isDir.boolValue {
                        _ = self.requestJITToken(for: fullPath)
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
            
            // Fallback: normaler Verzeichniszugriff (eigener Container / bereits freigegebene Pfade)
            if results.isEmpty, responsible == nil {
                if let files = try? fm.contentsOfDirectory(atPath: path) {
                    for name in files {
                        let fullPath = (path as NSString).appendingPathComponent(name)
                        var isDir: ObjCBool = false
                        fm.fileExists(atPath: fullPath, isDirectory: &isDir)
                        
                        _ = self.requestJITToken(for: fullPath)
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
            let lowered = query.lowercased()
            
            // Scanne parallel alle freigeschalteten Basispfade ab — jeder über seinen zuständigen Exploit
            for root in self.discoveredContainers {
                guard let exploit = self.exploit(for: root) else { continue }
                for subPath in exploit.listDirectory(at: root, maxInode: 150000) {
                    let name = (subPath as NSString).lastPathComponent
                    if name.lowercased().contains(lowered) {
                        var isDir: ObjCBool = false
                        fm.fileExists(atPath: subPath, isDirectory: &isDir)
                        let isWritable = fm.isWritableFile(atPath: subPath)
                        searchResults.append(SosliFileItem(name: name, path: subPath, isDirectory: isDir.boolValue, size: 0, permissions: isWritable ? "RW" : "R"))
                    }
                }
            }
            DispatchQueue.main.async { completion(searchResults) }
        }
    }
    
    func triggerRespring() {
        print("[SosliEngine] Restarting RenderServer...")
        DispatchQueue.main.async {
            NSObject.forceRespring(150)
        }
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
