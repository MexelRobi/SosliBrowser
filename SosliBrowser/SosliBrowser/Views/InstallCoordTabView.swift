import SwiftUI
import Darwin

/// Own tab for the InstallCoordination escape.
///
/// Two separate things live here on purpose, because they carry two separate
/// risks:
///
/// 1. **TARGET PLIST / OPEN** — the class-13 traversal hands out a scope per
///    state directory, so a bookmark-style "browse the tree" flow is the wrong
///    shape. You type the plist (or any file inside the installcoordinationd
///    system group), press OPEN, the scope for exactly that path is requested
///    and the normal viewer opens it — a plist lands in
///    `SosliFileInspectorView`, which links to the editor.
///
/// 2. **RUN GRAPH** — the second half of the PoC: a forged promise graph is
///    written into `PromiseStaging`, `DataPromises` and `Coordinators`, and
///    `installcoordinationd` materializes it. This modifies daemon state, so it
///    sits in its own section, needs an explicit confirmation, backs up what it
///    replaces, and prints a step-by-step log.
struct InstallCoordTabView: View {
    @ObservedObject var engine: SosliEngine

    // Scope / viewer half
    @State private var targetPath: String = InstallCoordPrimitive.root
    @State private var openedPath: String?
    @State private var status: String?
    @State private var statusIsError = false
    @State private var opening = false

    // Trigger half
    @State private var relativePath: String = "en.lproj/InfoPlist.strings"
    @State private var payloadText: String = InstallCoordTabView.defaultPayload
    @State private var useBackup = true
    @State private var allowWithoutCoordinator = false
    @State private var confirmRun = false
    @State private var running = false
    @State private var triggerLog: String = ""
    @State private var showLog = false
    @State private var triggerResult: String?
    @State private var diagnosing = false

    private static let defaultPayload = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" \
    "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict/>
    </plist>
    """

    /// Quick fill targets — the directories the PoC documents.
    private var presets: [String] {
        InstallCoordPrimitive.stateDirectories.map {
            InstallCoordPrimitive.stateDirectory($0)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                targetSection
                diagnoseSection
                triggerSection
                scopeInfo
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationDestination(item: $openedPath) { path in
            openedDestination(for: path)
        }
        .sheet(isPresented: $showLog) { logSheet }
    }

    // MARK: - Scope half

    private var targetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TARGET PLIST")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(.gray).tracking(2)

            TextField("/private/var/.../Coordinators/<uuid>.plist", text: $targetPath)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white)
                .tint(.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(Color.white.opacity(0.02))
                .overlay(RoundedRectangle(cornerRadius: 1)
                    .stroke(Color.white.opacity(0.08), lineWidth: 0.5))

            Button(action: open) {
                HStack(spacing: 10) {
                    if opening {
                        ProgressView().tint(.black).scaleEffect(0.8)
                    } else {
                        Text("OPEN")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .tracking(2)
                    }
                }
                .foregroundColor(.black)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(Color.white)
            }
            .disabled(opening || targetPath.trimmingCharacters(in: .whitespaces).isEmpty)
            .opacity(opening ? 0.6 : 1)

            if let status {
                Text(status)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(statusIsError ? .orange : .green.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: 6) {
                ForEach(presets, id: \.self) { path in
                    Button {
                        targetPath = path
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.badge.gearshape")
                                .font(.system(size: 11, weight: .ultraLight))
                                .foregroundColor(.white.opacity(0.7))
                            Text((path as NSString).lastPathComponent)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.white.opacity(0.7))
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.02))
            .overlay(RoundedRectangle(cornerRadius: 1)
                .stroke(Color.white.opacity(0.04), lineWidth: 0.5))
        }
    }

    // MARK: - Trigger half

    private var triggerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("RUN GRAPH (SECOND HALF)")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(.gray).tracking(2)

            Text("Writes a forged promise graph into the daemon's state directories. installcoordinationd then materializes it and follows the final symlink at <bundle>/<relative path>.")
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(.gray.opacity(0.8))

            TextField("en.lproj/InfoPlist.strings", text: $relativePath)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white)
                .tint(.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(Color.white.opacity(0.02))
                .overlay(RoundedRectangle(cornerRadius: 1)
                    .stroke(Color.white.opacity(0.08), lineWidth: 0.5))

            TextEditor(text: $payloadText)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.white)
                .tint(.white)
                .scrollContentBackground(.hidden)
                .background(Color(red: 0.03, green: 0.03, blue: 0.05))
                .frame(height: 110)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Toggle(isOn: $useBackup) {
                Text("Back up state files before replacing")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.7))
            }
            .tint(.white)

            Toggle(isOn: $allowWithoutCoordinator) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Deliver without coordinator")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white.opacity(0.7))
                    Text("Writes placeholder + dictionary only. Nothing commits them — an observation run, not a working chain.")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray.opacity(0.8))
                }
            }
            .tint(.orange)

            Button(action: { confirmRun = true }) {
                HStack(spacing: 10) {
                    if running {
                        ProgressView().tint(.orange).scaleEffect(0.8)
                    } else {
                        Text("RUN GRAPH")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .tracking(2)
                    }
                }
                .foregroundColor(.orange)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(Color.orange.opacity(0.05))
                .overlay(RoundedRectangle(cornerRadius: 1)
                    .stroke(Color.orange.opacity(0.3), lineWidth: 0.5))
            }
            .disabled(running)
            .confirmationDialog("Write state into installcoordinationd?",
                                isPresented: $confirmRun,
                                titleVisibility: .visible) {
                Button("Run graph", role: .destructive) { runTrigger() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This copies files into PromiseStaging, DataPromises and Coordinators. The daemon may then write to the path you entered.")
            }

            if let triggerResult {
                Text(triggerResult)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !triggerLog.isEmpty {
                Button("SHOW LOG") { showLog = true }
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(Color.white.opacity(0.02))
                    .overlay(RoundedRectangle(cornerRadius: 1)
                        .stroke(Color.white.opacity(0.06), lineWidth: 0.5))
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.02))
        .overlay(RoundedRectangle(cornerRadius: 1)
            .stroke(Color.white.opacity(0.04), lineWidth: 0.5))
    }

    /// Entry diagnostic: one query per documented partDomain, no lease kept.
    /// Answers "is class 13 refused, or does it resolve without a token?" — the
    /// question the browse view cannot answer, because empty and unreachable
    /// look identical there.
    private var diagnoseSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ENTRY DIAGNOSTIC")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(.gray).tracking(2)

            Button(action: runDiagnose) {
                HStack(spacing: 10) {
                    if diagnosing {
                        ProgressView().tint(.white).scaleEffect(0.8)
                    } else {
                        Text("RUN DIAGNOSTIC")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .tracking(2)
                    }
                }
                .foregroundColor(.white.opacity(0.85))
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(Color.white.opacity(0.03))
                .overlay(RoundedRectangle(cornerRadius: 1)
                    .stroke(Color.white.opacity(0.12), lineWidth: 0.5))
            }
            .disabled(diagnosing)
        }
        .padding(14)
        .background(Color.white.opacity(0.02))
        .overlay(RoundedRectangle(cornerRadius: 1)
            .stroke(Color.white.opacity(0.04), lineWidth: 0.5))
    }

    private var scopeInfo: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SCOPE")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(.gray).tracking(2)
            Text("class 13 · systemgroup.com.apple.installcoordinationd")
            Text("part 3 (Library/Caches) → ../InstallCoordination/<part>")
            Text("Only paths below \(InstallCoordPrimitive.root) are granted.")
                .foregroundColor(.gray.opacity(0.7))
        }
        .font(.system(size: 9, design: .monospaced))
        .foregroundColor(.gray)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var logSheet: some View {
        NavigationStack {
            ScrollView {
                Text(triggerLog)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .textSelection(.enabled)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("GRAPH LOG")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("CLOSE") { showLog = false }
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white.opacity(0.7))
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func openedDestination(for path: String) -> some View {
        if isDirectory(path) {
            SosliSubBrowserView(engine: engine, currentPath: path)
        } else {
            FileViewerRouter.destination(engine: engine, path: path)
        }
    }

    // MARK: - Actions

    /// Requests the scope for exactly the typed path, then opens it in the
    /// matching viewer. Goes through normal routing, so the module that owns the
    /// path is the one asked — no second, parallel implementation.
    private func open() {
        let typed = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.hasPrefix("/") else {
            status = "Target must be an absolute path."
            statusIsError = true
            return
        }
        let path = (typed as NSString).standardizingPath

        // Routing reads published state — resolve it on main, run the grant off
        // main (the query talks to containermanagerd).
        guard let exploit = engine.exploit(for: path) else {
            status = "No primitive claims this path — it has to live below \(InstallCoordPrimitive.root)."
            statusIsError = true
            return
        }

        opening = true
        status = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        DispatchQueue.global(qos: .userInitiated).async {
            let handle = exploit.runJIT(for: path)

            var detail = ""
            if exploit.name == "installcoord" {
                detail = InstallCoordTabView.consumeStatus()
            }

            let access = SosliAccess.probe(path: path)
            let probeErrno = errno
            DispatchQueue.main.async {
                opening = false
                guard handle >= 0 else {
                    status = "OPEN failed (code \(handle)) — \(detail.isEmpty ? "no detail" : detail)"
                    statusIsError = true
                    return
                }
                guard access != .none else {
                    status = "Scope active (handle \(handle)), but the path is not accessible: \(SosliEngine.errnoName(probeErrno))"
                    statusIsError = true
                    return
                }
                status = "Scope active (handle \(handle), \(access.badge)) — \(detail)"
                statusIsError = false
                openedPath = path
            }
        }
    }

    private func runDiagnose() {
        diagnosing = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        DispatchQueue.global(qos: .userInitiated).async {
            var report = ""
            if let raw = installcoord_diagnose() {
                report = String(cString: raw)
                free(raw)
            }

            DispatchQueue.main.async {
                diagnosing = false
                triggerLog = report
                showLog = report.isEmpty ? false : true
                if report.isEmpty {
                    triggerResult = "Diagnostic produced no output."
                }
            }
        }
    }

    private func runTrigger() {
        let relative = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = Data(payloadText.utf8)

        running = true
        triggerResult = nil
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()

        let backupRoot: String? = useBackup
            ? (NSHomeDirectory() as NSString).appendingPathComponent(
                "Library/Caches/installcoord-backups/" + Self.stamp())
            : nil

        DispatchQueue.global(qos: .userInitiated).async {
            var logPointer: UnsafeMutablePointer<CChar>?
            var touched = false

            let delivered: Int32 = relative.withCString { relativeCString in
                Self.withOptionalCString(backupRoot) { backupCString in
                    payload.withUnsafeBytes { raw in
                        installcoord_run_trigger(
                            relativeCString,
                            raw.baseAddress,
                            raw.count,
                            backupCString,
                            allowWithoutCoordinator,
                            &logPointer,
                            &touched)
                    }
                }
            }

            var logText = ""
            if let pointer = logPointer {
                logText = String(cString: pointer)
                installcoord_free_log(pointer)
            }

            DispatchQueue.main.async {
                running = false
                triggerLog = logText
                if !logText.isEmpty { showLog = true }

                if delivered == 1 {
                    triggerResult = "Graph delivered — daemon state modified."
                } else if touched {
                    triggerResult = "Commit failed and was rolled back. See log."
                } else {
                    triggerResult = "Nothing was written to daemon state. See log."
                }
                if let backupRoot {
                    triggerResult? += "\nBackups: \(backupRoot)"
                }
            }
        }
    }

    // MARK: - Helpers

    private static func consumeStatus() -> String {
        guard let raw = installcoord_status() else { return "" }
        defer { free(raw) }
        return String(cString: raw)
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    /// Runs `body` with a C string, or with NULL when there is no value.
    private static func withOptionalCString<Result>(
        _ value: String?,
        _ body: (UnsafePointer<CChar>?) -> Result) -> Result {
        guard let value else { return body(nil) }
        return value.withCString { body($0) }
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
