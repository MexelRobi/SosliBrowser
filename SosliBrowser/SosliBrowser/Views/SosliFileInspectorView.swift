import SwiftUI
import Darwin

/// Content inspection for extensionless iOS caches.
///
/// The router no longer trusts the file name: it sniffs magic bytes first and
/// only falls back to the extension. A `bplist` opens deserialised (XML + JSON),
/// anything unknown gets a hex/ASCII preview of the first 4 KB.
struct SosliFileInspectorView: View {
    @ObservedObject var engine: SosliEngine
    let path: String

    enum RenderMode: String, CaseIterable {
        case xml  = "XML"
        case json = "JSON"
        case text = "TEXT"
        case hex  = "HEX"
    }

    @State private var item: SosliFileItem?
    @State private var magic: FileMagicType = .data
    @State private var renderMode: RenderMode = .hex
    @State private var xmlText: String?
    @State private var jsonText: String?
    @State private var plainText: String?
    @State private var hexLines: [String] = []
    @State private var note: String?
    @State private var loading = true
    @State private var availableModes: [RenderMode] = [.hex]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loading {
                ProgressView().tint(.white).scaleEffect(1.5)
            } else {
                VStack(spacing: 0) {
                    header
                    Divider().background(Color.white.opacity(0.08))
                    content
                }
            }
        }
        .navigationTitle((path as NSString).lastPathComponent.prefix(24))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(destination: SosliTextEditorView(engine: engine, filePath: path)) {
                    Text("EDIT")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                }
            }
        }
        .onAppear(perform: load)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: magic.symbol)
                    .font(.system(size: 12, weight: .ultraLight)).foregroundColor(.white.opacity(0.7))
                Text(magic.rawValue.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1.5)
                    .foregroundColor(.white)
                Spacer()
                if let item {
                    Text(item.detailLine)
                        .font(.system(size: 9, design: .monospaced)).foregroundColor(.gray)
                        .lineLimit(1)
                }
            }
            if let note {
                Text(note)
                    .font(.system(size: 9, design: .monospaced)).foregroundColor(.orange)
            }
            if availableModes.count > 1 {
                Picker("", selection: $renderMode) {
                    ForEach(availableModes, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color(red: 0.04, green: 0.04, blue: 0.06))
    }

    // MARK: - Content

    private var currentText: String? {
        switch renderMode {
        case .xml:  return xmlText
        case .json: return jsonText
        case .text: return plainText
        case .hex:  return nil
        }
    }

    @ViewBuilder
    private var content: some View {
        if let currentText {
            ScrollView([.horizontal, .vertical]) {
                Text(currentText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.green.opacity(0.9))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(hexLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.green.opacity(0.9))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Loading

    private struct Built {
        var xml: String?
        var json: String?
        var text: String?
        var hex: [String] = []
        var note: String?
        var modes: [RenderMode] = [.hex]
        var defaultMode: RenderMode = .hex
    }

    private func load() {
        engine.requestJITTokenAsync(for: path) { _ in }
        DispatchQueue.global(qos: .userInitiated).async {
            let detected = FileMagic.detect(path: path)
            let built = Self.build(path: path, magic: detected)
            let resolvedItem = SosliEngine.makeItem(at: path, engine: nil)

            DispatchQueue.main.async {
                self.item = resolvedItem
                self.magic = detected
                self.xmlText = built.xml
                self.jsonText = built.json
                self.plainText = built.text
                self.hexLines = built.hex
                self.note = built.note
                self.availableModes = built.modes
                self.renderMode = built.defaultMode
                self.loading = false
            }
        }
    }

    private static func build(path: String, magic: FileMagicType) -> Built {
        var out = Built()

        switch magic {
        case .bplist:
            guard let data = readPrefix(path: path, maxBytes: 16 * 1024 * 1024) else {
                out.note = "bplist header found but the file could not be read"
                out.hex = hexDump(path: path, limit: 4096)
                return out
            }
            guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
                out.note = "bplist header found but deserialisation failed — showing hex"
                out.hex = hexDump(path: path, limit: 4096)
                return out
            }
            if let xmlData = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                out.xml = String(data: xmlData, encoding: .utf8)
            }
            out.json = jsonString(from: plist)
            out.text = out.xml ?? describe(plist)
            out.modes = [.xml, .json, .text, .hex]
            out.defaultMode = .xml

        case .xmlPlist, .text:
            let data = readPrefix(path: path, maxBytes: 1024 * 1024)
            if let data {
                out.text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                if magic == .xmlPlist,
                   let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
                    out.json = jsonString(from: obj)
                }
            }
            out.hex = hexDump(path: path, limit: 2048)
            out.modes = out.json != nil ? [.text, .json, .hex] : [.text, .hex]
            out.defaultMode = .text

        case .sqlite:
            out.note = "SQLite database — use the table viewer for rows, hex shows the header"
            out.hex = hexDump(path: path, limit: 2048)
            out.modes = [.hex]

        default:
            if magic.isImage {
                out.note = "\(magic.rawValue) image detected — use the image viewer for a preview"
            }
            out.hex = hexDump(path: path, limit: 4096)
            out.modes = [.hex]
        }
        return out
    }

    // MARK: - Formatting helpers

    static func readPrefix(path: String, maxBytes: Int) -> Data? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: min(maxBytes, 8 * 1024 * 1024))
        let n = read(fd, &buffer, buffer.count)
        guard n > 0 else { return nil }
        return Data(bytes: buffer, count: n)
    }

    /// Renders a plist object as indented JSON. JSON cannot express Date/Data,
    /// so those are stringified rather than dropped.
    static func jsonString(from object: Any) -> String? {
        func sanitize(_ value: Any) -> Any {
            switch value {
            case let dict as [String: Any]:
                return dict.mapValues(sanitize)
            case let dict as [AnyHashable: Any]:
                var out: [String: Any] = [:]
                for (k, v) in dict { out["\(k)"] = sanitize(v) }
                return out
            case let arr as [Any]:
                return arr.map(sanitize)
            case let date as Date:
                return ISO8601DateFormatter().string(from: date)
            case let data as Data:
                return "<\(data.count) bytes> " + data.prefix(32).map { String(format: "%02x", $0) }.joined()
            case let num as NSNumber:
                if CFGetTypeID(num) == CFBooleanGetTypeID() { return num.boolValue }
                return num
            case is NSNull:
                return NSNull()
            default:
                return "\(value)"
            }
        }
        let clean = sanitize(object)
        guard JSONSerialization.isValidJSONObject(clean),
              let data = try? JSONSerialization.data(withJSONObject: clean,
                                                     options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    static func describe(_ object: Any) -> String {
        if let dict = object as? [String: Any] {
            return dict.map { "\($0.key) = \($0.value)" }.sorted().joined(separator: "\n")
        }
        if let arr = object as? [Any] {
            return arr.enumerated().map { "[\($0.offset)] \($0.element)" }.joined(separator: "\n")
        }
        return "\(object)"
    }

    /// Hex + ASCII dump, 16 bytes per line, capped so the view stays light.
    static func hexDump(path: String, limit: Int) -> [String] {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return ["<unreadable — permission denied>"] }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: limit)
        let n = read(fd, &buffer, buffer.count)
        guard n > 0 else { return ["<empty>"] }

        var out: [String] = []
        var offset = 0
        while offset < n {
            let chunk = min(16, n - offset)
            var hexPart = ""
            var asciiPart = ""
            for i in 0..<chunk {
                let b = buffer[offset + i]
                hexPart += String(format: "%02X ", b)
                asciiPart += (b >= 32 && b < 127) ? String(UnicodeScalar(b)) : "."
            }
            while hexPart.count < 49 { hexPart += " " }
            out.append(String(format: "%08X  %@ |%@|", offset, hexPart, asciiPart))
            offset += chunk
        }
        return out
    }
}
