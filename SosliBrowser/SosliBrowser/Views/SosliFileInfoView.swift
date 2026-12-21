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
    @State private var ownerLabel = ""
    @State private var groupLabel = ""
    @State private var creationStr = ""
    @State private var modifiedStr = ""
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
        return item.isDirectory ? "Directory" : "File"
    }

    private var sizeLabel: String {
        item.size == 0
            ? (item.isDirectory ? "—" : "size locked")
            : ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)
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
                    infoRow("POSIX", posixPerms)
                    infoRow("Owner", ownerLabel)
                    infoRow("Group", groupLabel)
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

    private func loadMetadata() {
        let fm = FileManager.default
        let attrs = try? fm.attributesOfItem(atPath: item.path)

        // POSIX permissions as octal (e.g. 755)
        if let perms = attrs?[.posixPermissions] as? NSNumber {
            let octal = String(perms.int16Value, radix: 8)
            posixPerms = "\(octal) (\(perms.int16Value))"
        } else {
            posixPerms = "—"
        }

        // Owner / group (UID/GID names may be unavailable for foreign IDs)
        if let uid = attrs?[.ownerAccountID] as? NSNumber {
            let name = (attrs?[.ownerAccountName] as? String).map { " (\($0))" } ?? ""
            ownerLabel = "\(uid.intValue)\(name)"
        } else { ownerLabel = "—" }

        if let gid = attrs?[.groupOwnerAccountID] as? NSNumber {
            let name = (attrs?[.groupOwnerAccountName] as? String).map { " (\($0))" } ?? ""
            groupLabel = "\(gid.intValue)\(name)"
        } else { groupLabel = "—" }

        // Dates
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let d = attrs?[.creationDate] as? Date { creationStr = fmt.string(from: d) }
        else { creationStr = "—" }
        if let d = attrs?[.modificationDate] as? Date { modifiedStr = fmt.string(from: d) }
        else { modifiedStr = "—" }

        // Symlink detection + target
        if let type = attrs?[.type] as? FileAttributeType, type == .typeSymbolicLink {
            isSymlink = true
            symlinkTarget = (try? fm.destinationOfSymbolicLink(atPath: item.path)) ?? "—"
        }

        // Access flags
        readable = fm.isReadableFile(atPath: item.path)
        writable = fm.isWritableFile(atPath: item.path)
        executable = fm.isExecutableFile(atPath: item.path)
    }
}
