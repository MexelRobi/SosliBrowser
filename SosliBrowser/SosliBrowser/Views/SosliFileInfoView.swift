import SwiftUI
import UniformTypeIdentifiers

/// File details sheet, Sosli-styled.
/// Structure modeled after Filos' InfoViewer (jailbreakdotparty/Filos),
/// restyled to Sosli's black/serif/monospace aesthetic.
struct SosliFileInfoView: View {
    @Environment(\.dismiss) var dismiss
    let item: SosliFileItem

    // MARK: - Collected metadata (read once on appear)

    @State private var posixPerms = ""
    @State private var symbolicPerms = ""
    @State private var ownerLabel = ""
    @State private var groupLabel = ""
    @State private var creationStr = ""
    @State private var modifiedStr = ""
    @State private var loading = true
    @State private var isSymlink = false
    @State private var symlinkTarget = ""
    @State private var readable = false
    @State private var writable = false
    @State private var executable = false

    private var utType: String {
        if item.isDirectory { return "public.directory" }
        if let type = UTType(filenameExtension: (item.path as NSString).pathExtension) {
            return type.identifier
        }
        return "public.data"
    }

    private var typeLabel: String {
        if isSymlink { return "Symlink" }
        return item.kind.label
    }

    private var sizeLabel: String {
        if item.isDirectory { return "—" }
        if item.isLocked && item.size == 0 { return "[locked]" }
        let exact = SosliFileItem.exactBytes(item.size)
        let readableSize = ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        return "\(exact) B (\(readableSize))"
    }

    var body: some View {
        NavigationView {
            List {
                // MARK: General
                Section {
                    infoRow("Name", item.name)
                    infoRow("Path", item.path)
                    if isSymlink { infoRow("Destination", symlinkTarget) }
                    infoRow("Size", sizeLabel)
                    infoRow("Type", typeLabel)
                } header: {
                    sectionHeader("General", symbol: "doc")
                }

                // MARK: File
                Section {
                    infoRow("UTType", utType)
                    infoRow("Created", creationStr)
                    infoRow("Modified", modifiedStr)
                } header: {
                    sectionHeader("File", symbol: "clock")
                }

                // MARK: Permissions
                Section {
                    infoRow("Mode", posixPerms.isEmpty ? "—" : "\(symbolicPerms)  \(posixPerms)")
                    infoRow("Owner", ownerLabel)
                    infoRow("Group", groupLabel)
                    infoRow("Effective", item.accessDescription)
                    boolRow("Readable", readable)
                    boolRow("Writable", writable)
                    boolRow("Executable", executable)
                } header: {
                    sectionHeader("Permissions", symbol: "shield")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("\(typeLabel) Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.6))
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onAppear(perform: loadMetadata)
    }

    // MARK: - Row builders (Sosli style)

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .tracking(1)
                .foregroundColor(.gray)
            Spacer(minLength: 16)
            Text(value)
                .font(.system(size: 12, weight: .light, design: .serif))
                .foregroundColor(.white.opacity(0.85))
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
        .contextMenu {
            Button {
                UIPasteboard.general.string = value
            } label: {
                Label("Copy \(label)", systemImage: "doc.on.doc")
            }
        }
    }

    private func boolRow(_ label: String, _ value: Bool) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .tracking(1)
                .foregroundColor(.gray)
            Spacer()
            Text(value ? "YES" : "NO")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(value ? .green : .red)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.04))
                .cornerRadius(2)
        }
        .padding(.vertical, 2)
        .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
    }

    private func sectionHeader(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .ultraLight))
            Text(title.uppercased())
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .tracking(2)
        }
        .foregroundColor(.gray)
    }

    // MARK: - Metadata loading

    /// Reads everything from `lstat` rather than FileManager: on escaped paths
    /// `attributesOfItem` returns nil for entries we can still stat, which made
    /// the sheet show a wall of dashes for perfectly readable files.
    ///
    /// The work runs off-main: resolving names via getpwuid/getgrgid and probing
    /// access can stall on a locked path, and doing it in `onAppear` blocked the
    /// sheet's presentation animation.
    private func loadMetadata() {
        let path = item.path
        DispatchQueue.global(qos: .userInitiated).async {
            let meta = Self.collect(path: path)

            DispatchQueue.main.async {
                posixPerms = meta.posixPerms
                symbolicPerms = meta.symbolicPerms
                ownerLabel = meta.ownerLabel
                groupLabel = meta.groupLabel
                creationStr = meta.creationStr
                modifiedStr = meta.modifiedStr
                isSymlink = meta.isSymlink
                symlinkTarget = meta.symlinkTarget
                readable = meta.readable
                writable = meta.writable
                executable = meta.executable
                loading = false
            }
        }
    }

    private struct Metadata {
        var posixPerms = ""
        var symbolicPerms = ""
        var ownerLabel = ""
        var groupLabel = ""
        var creationStr = ""
        var modifiedStr = ""
        var isSymlink = false
        var symlinkTarget = ""
        var readable = false
        var writable = false
        var executable = false
    }

    private static func collect(path: String) -> Metadata {
        var meta = Metadata()
        var st: stat = stat()
        let ok = Darwin.lstat(path, &st) == 0

        if ok {
            let mode = st.st_mode
            meta.posixPerms = String(mode & 0o7777, radix: 8)
            meta.symbolicPerms = SosliAccess.symbolicMode(mode)

            meta.ownerLabel = "\(st.st_uid)\(Self.name(forUID: st.st_uid).map { " (\($0))" } ?? "")"
            meta.groupLabel = "\(st.st_gid)\(Self.name(forGID: st.st_gid).map { " (\($0))" } ?? "")"

            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let modDate = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            meta.modifiedStr = fmt.string(from: modDate)
            let chgDate = Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec))
            // iOS rarely keeps a real birthtime; st_birthtimespec is the honest
            // source when the filesystem has one.
            let birth = st.st_birthtimespec.tv_sec > 0
                ? Date(timeIntervalSince1970: TimeInterval(st.st_birthtimespec.tv_sec))
                : nil
            meta.creationStr = birth.map { fmt.string(from: $0) }
                ?? "— (ctime \(fmt.string(from: chgDate)))"

            if (mode & S_IFMT) == S_IFLNK {
                meta.isSymlink = true
                var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
                meta.symlinkTarget = readlink(path, &buf, buf.count - 1) > 0
                    ? String(cString: buf) : "—"
            }
        } else {
            meta.ownerLabel = "— (lstat failed: errno \(errno))"
            meta.groupLabel = "—"
            meta.creationStr = "—"
            meta.modifiedStr = "—"
        }

        // Effective access, recomputed so the sheet is always live even if the
        // row was rendered minutes ago.
        let live = SosliAccess.probe(path: path)
        meta.readable = live.canRead
        meta.writable = live.canWrite
        meta.executable = live.canExecute
        return meta
    }

    private static func name(forUID uid: uid_t) -> String? {
        guard let pw = getpwuid(uid), let name = pw.pointee.pw_name else { return nil }
        return String(cString: name)
    }

    private static func name(forGID gid: gid_t) -> String? {
        guard let gr = getgrgid(gid), let name = gr.pointee.gr_name else { return nil }
        return String(cString: name)
    }
}
