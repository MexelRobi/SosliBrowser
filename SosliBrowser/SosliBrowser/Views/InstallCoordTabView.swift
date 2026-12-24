import SwiftUI
import Darwin

/// Own tab for the InstallCoordination escape.
///
/// The class-13 traversal does not hand out one broad root but a scope per
/// state directory, so a bookmark-style "browse the tree" flow is the wrong
/// shape for it. This tab takes an explicit target instead: the user types the
/// plist (or any file/directory inside the installcoordinationd system group),
/// hits OPEN, and the scope for exactly that path is requested. What opens is
/// the normal viewer — a plist lands in `SosliFileInspectorView`, which links
/// to the editor, so editing works the same way as from the browser.
///
/// Nothing is granted until OPEN is pressed: the query is a privilege request,
/// not a navigation step.
struct InstallCoordTabView: View {
    @ObservedObject var engine: SosliEngine

    @State private var targetPath: String = InstallCoordPrimitive.root
    @State private var openedPath: String?
    @State private var status: String?
    @State private var statusIsError = false
    @State private var opening = false

    /// Quick fill targets — the directories the PoC documents.
    private var presets: [String] {
        InstallCoordPrimitive.stateDirectories.map {
            InstallCoordPrimitive.stateDirectory($0)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let status {
                Text(status)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(statusIsError ? .orange : .green.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .background(Color.white.opacity(0.03))
            }
            presetsList
        }
        .background(Color.black.ignoresSafeArea())
        .navigationDestination(item: $openedPath) { path in
            openedDestination(for: path)
        }
    }

    // MARK: - Pieces

    private var header: some View {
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
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private var presetsList: some View {
        List {
            Section(header: Text("STATE DIRECTORIES")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(.gray)) {
                ForEach(presets, id: \.self) { path in
                    Button {
                        targetPath = path
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "folder.badge.gearshape")
                                .font(.system(size: 13, weight: .ultraLight))
                                .foregroundColor(.white)
                            VStack(alignment: .leading, spacing: 2) {
                                Text((path as NSString).lastPathComponent)
                                    .font(.system(size: 14, weight: .light, design: .serif))
                                    .foregroundColor(.white)
                                Text(path)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundColor(.gray)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 3)
                        .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
                    }
                }
            }

            Section(header: Text("SCOPE")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(.gray)) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("class 13 · systemgroup.com.apple.installcoordinationd")
                    Text("part 3 (Library/Caches) → ../InstallCoordination/<part>")
                    Text("Only paths below \(InstallCoordPrimitive.root) are granted.")
                        .foregroundColor(.gray.opacity(0.7))
                }
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(.gray)
                .padding(.vertical, 4)
                .listRowBackground(Color(red: 0.05, green: 0.05, blue: 0.07))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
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
    /// matching viewer. Uses the normal routing path, so the module that owns
    /// the path is the one asked — no second, parallel implementation.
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
                let raw = installcoord_status()
                detail = raw.map { String(cString: $0) } ?? ""
                free(raw)
            }

            let access = SosliAccess.probe(path: path)
            DispatchQueue.main.async {
                opening = false
                guard handle >= 0 else {
                    status = "OPEN failed (code \(handle)) — \(detail.isEmpty ? "no detail" : detail)"
                    statusIsError = true
                    return
                }
                guard access != .none else {
                    status = "Scope active (handle \(handle)), but the path does not exist: \(SosliEngine.errnoName(errno))"
                    statusIsError = true
                    return
                }
                status = "Scope active (handle \(handle), \(access.badge)) — \(detail)"
                statusIsError = false
                openedPath = path
            }
        }
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
