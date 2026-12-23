import SwiftUI
import Darwin

/// Text / plist / binary editor.
///
/// This is the editable counterpart to `SosliFileInspectorView` (which is
/// read-only on purpose). It edits in place, keeps a backup before the first
/// write, and reports failures instead of dismissing as if a write worked.
struct SosliTextEditorView: View {
    @ObservedObject var engine: SosliEngine
    let filePath: String

    @State private var fileContent = ""
    @State private var originalContent = ""
    @State private var isBinaryPlist = false
    @State private var loading = true
    @State private var status: String?
    @State private var statusIsError = false
    @State private var access: SosliAccess = .unknown
    @State private var showSaving = false
    @State private var mode: EditModeKind = .text
    @Environment(\.dismiss) var dismiss

    enum EditModeKind: String, CaseIterable, Identifiable {
        case text = "TEXT"
        case hex  = "HEX"
        var id: String { rawValue }
    }

    private var hasChanges: Bool { fileContent != originalContent }

    var body: some View {
        VStack(spacing: 0) {
            modeBar

            if let status {
                Text(status)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(statusIsError ? .orange : .green.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.white.opacity(0.03))
            }

            if loading {
                Spacer()
                ProgressView().tint(.white).scaleEffect(1.4)
                Spacer()
            } else if mode == .hex {
                SosliHexEditor(path: filePath, onSaved: { message, ok in
                    status = message
                    statusIsError = !ok
                })
            } else {
                TextEditor(text: $fileContent)
                    .font(.system(size: 11, weight: .light, design: .monospaced))
                    .foregroundColor(.white)
                    .tint(.white)
                    .scrollContentBackground(.hidden)
                    .background(Color(red: 0.03, green: 0.03, blue: 0.05))
                    .padding(10)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(!access.canWrite && access != .unknown)
            }
        }
        .background(Color.black)
        .navigationTitle((filePath as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: downloadCopy) {
                    Image(systemName: showSaving ? "hourglass" : "arrow.down.circle")
                        .foregroundColor(showSaving ? .gray : .white)
                }
                .disabled(showSaving)
                Button(action: save) {
                    Text("SAVE")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(hasChanges ? .green : .gray)
                }
                .disabled(!hasChanges || showSaving)
            }
        }
        .onAppear(perform: load)
    }

    /// Mode switch as a full-width row instead of a segmented control squeezed
    /// into the navigation bar next to SAVE. Two large tap targets, always
    /// visible, with the active mode underlined.
    @ViewBuilder
    private var modeBar: some View {
        if isBinaryPlist {
            HStack(spacing: 0) {
                ForEach(EditModeKind.allCases) { kind in
                    Button(action: {
                        guard mode != kind else { return }
                        mode = kind
                    }) {
                        VStack(spacing: 5) {
                            Text(kind.rawValue)
                                .font(.system(size: 11,
                                              weight: mode == kind ? .semibold : .light,
                                              design: .monospaced))
                                .tracking(2)
                                .foregroundColor(mode == kind ? .white : .white.opacity(0.4))
                            Rectangle()
                                .fill(mode == kind ? Color.white : Color.clear)
                                .frame(height: 1.5)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Color(red: 0.04, green: 0.04, blue: 0.06))
            Divider().background(Color.white.opacity(0.08))
        }
    }

    // MARK: - Load

    private func load() {
        engine.requestJITTokenAsync(for: filePath) { _ in }
        DispatchQueue.global(qos: .userInitiated).async {
            let access = SosliAccess.probe(path: filePath)
            let magic = FileMagic.detect(path: filePath)
            var content = ""
            var binaryPlist = false

            if let data = SosliFileInspectorView.readPrefix(path: filePath, maxBytes: 16 * 1024 * 1024) {
                if magic == .bplist {
                    binaryPlist = true
                    if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                       let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                        content = String(data: xml, encoding: .utf8) ?? ""
                    }
                } else {
                    content = String(data: data, encoding: .utf8)
                        ?? String(decoding: data, as: UTF8.self)
                }
            }

            DispatchQueue.main.async {
                fileContent = content
                originalContent = content
                isBinaryPlist = binaryPlist
                self.access = access
                loading = false
                if !access.canWrite && access != .unknown {
                    status = "Read-only (\(access.description)) — saving will fail"
                    statusIsError = true
                }
            }
        }
    }

    // MARK: - Save

    private func save() {
        let content = fileContent
        let asBinary = isBinaryPlist && mode == .text
        let target = filePath
        showSaving = true

        DispatchQueue.global(qos: .userInitiated).async {
            var payload: Data?
            var failure: String?

            if asBinary {
                // The buffer is XML (that is what we handed to the user); it has
                // to go back to binary or the file's owner will fail to parse it.
                if let xmlData = content.data(using: .utf8) {
                    if let plist = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil),
                       let binary = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0) {
                        payload = binary
                    } else {
                        failure = "Invalid plist — not saved"
                    }
                }
            } else {
                payload = content.data(using: .utf8)
            }

            if failure == nil, let payload {
                // Backup once, before the first destructive write, so a botched
                // edit of a system plist is recoverable from Documents.
                Self.backupOnce(target: target)
                do {
                    try payload.write(to: URL(fileURLWithPath: target), options: .atomic)
                } catch {
                    failure = "Write failed: \(error.localizedDescription)"
                }
            }

            // cfprefsd caches Preferences plists in memory; a direct write is
            // invisible to the owning daemon until the domain is synchronised.
            var prefNote: String?
            if failure == nil, target.contains("/Library/Preferences/") {
                let domain = (target as NSString).lastPathComponent
                    .replacingOccurrences(of: ".plist", with: "")
                let synced = CFPreferencesAppSynchronize(domain as CFString)
                prefNote = "cfprefsd sync: \(synced)"
            }

            let message: String
            let isError: Bool
            if let failure {
                message = failure
                isError = true
            } else {
                message = "Saved \(payload?.count ?? 0) B" + (prefNote.map { " · \($0)" } ?? "")
                isError = false
            }

            DispatchQueue.main.async {
                showSaving = false
                status = message
                statusIsError = isError
                if !isError {
                    originalContent = content
                    engine.log.append("\n[Editor] \(target): \(message)")
                    // Stay in the editor: a successful save should not also
                    // close the screen the user may still be working in.
                }
            }
        }
    }

    private func downloadCopy() {
        let item = SosliFileItem(name: (filePath as NSString).lastPathComponent,
                                 path: filePath, isDirectory: false, size: 0)
        _ = engine.downloadToDocuments(for: item)
    }

    /// Keeps exactly one `.bak` in Documents per edited file.
    private static func backupOnce(target: String) {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let name = (target as NSString).lastPathComponent + ".bak"
        let dest = docs.appendingPathComponent(name)
        guard !fm.fileExists(atPath: dest.path) else { return }
        try? fm.copyItem(atPath: target, toPath: dest.path)
    }
}

// MARK: - Hex editor

/// Byte-level editor: patch one file offset from its hex representation.
/// Deliberately minimal — hex editing a system file is a last-resort operation,
/// so this edits a single byte at an explicit offset rather than pretending to
/// be a full binary editor.
struct SosliHexEditor: View {
    let path: String
    var onSaved: (String, Bool) -> Void

    @State private var lines: [HexLine] = []
    @State private var totalSize: Int64 = 0
    @State private var offsetInput = ""
    @State private var byteInput = ""
    @State private var loading = true

    struct HexLine: Identifiable {
        let id = UUID()
        let offset: Int
        let hex: String
        let ascii: String
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("offset", text: $offsetInput)
                    .keyboardType(.numbersAndPunctuation)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white).tint(.white)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.06)))
                    .frame(width: 90)
                TextField("AA BB", text: $byteInput)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white).tint(.white)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.06)))
                Button("PATCH") { patch() }
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.black)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(Color.white))
            }
            .padding(.horizontal, 10).padding(.vertical, 8)

            Divider().background(Color.white.opacity(0.08))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(lines) { line in
                        HStack(spacing: 8) {
                            Text(String(format: "%08X", line.offset))
                                .foregroundColor(.gray)
                            Text(line.hex)
                                .foregroundColor(.green.opacity(0.9))
                            Text("|\(line.ascii)|")
                                .foregroundColor(.white.opacity(0.4))
                        }
                        .font(.system(size: 10, design: .monospaced))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            let preview = SosliFileInspectorView.hexDump(path: path, limit: 4096)
            var parsed: [HexLine] = []
            for line in preview {
                // Format is "%08X  <hex> |ascii|"
                let offsetHex = String(line.prefix(8))
                let offset = Int(offsetHex, radix: 16) ?? 0
                var body = String(line.dropFirst(8))
                var ascii = ""
                if let barStart = body.firstIndex(of: "|"),
                   let barEnd = body.lastIndex(of: "|"), barStart < barEnd {
                    ascii = String(body[body.index(after: barStart)..<barEnd])
                    body = String(body[body.startIndex..<barStart])
                }
                parsed.append(HexLine(offset: offset,
                                      hex: body.trimmingCharacters(in: .whitespaces),
                                      ascii: ascii))
            }
            var st: stat = stat()
            let size = Darwin.lstat(path, &st) == 0 ? Int64(st.st_size) : 0
            DispatchQueue.main.async {
                lines = parsed
                totalSize = size
                loading = false
            }
        }
    }

    private func patch() {
        guard let offset = parseOffset(offsetInput) else {
            onSaved("Enter a valid offset (decimal or 0x…)", true); return
        }
        guard let bytes = parseBytes(byteInput), !bytes.isEmpty else {
            onSaved("Enter bytes as hex, e.g. 00 FF 1A", true); return
        }
        let target = path
        DispatchQueue.global(qos: .userInitiated).async {
            let fd = open(target, O_WRONLY | O_CLOEXEC)
            guard fd >= 0 else {
                let err = String(cString: strerror(errno))
                DispatchQueue.main.async { onSaved("Cannot open for writing: \(err)", true) }
                return
            }
            defer { close(fd) }
            var payload = bytes
            let written = pwrite(fd, &payload, payload.count, off_t(offset))
            DispatchQueue.main.async {
                if written == payload.count {
                    onSaved("Patched \(payload.count) byte(s) at 0x\(String(offset, radix: 16))", false)
                    load()
                } else {
                    onSaved("Short write (\(written) of \(payload.count))", true)
                }
            }
        }
    }

    private func parseOffset(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("0x") { return Int(trimmed.dropFirst(2), radix: 16) }
        return Int(trimmed)
    }

    private func parseBytes(_ text: String) -> [UInt8]? {
        let cleaned = text.replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: " ", with: "")
        guard cleaned.count % 2 == 0, !cleaned.isEmpty else { return nil }
        var out: [UInt8] = []
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }
}
