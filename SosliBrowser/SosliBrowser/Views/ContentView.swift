import SwiftUI

struct ContentView: View {
    @StateObject private var engine = SosliEngine()
    @State private var openBrowser = false
    @State private var displayOptions = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                // (dark scheme is forced on the whole hierarchy below)

                VStack {
                    Circle().fill(Color.white.opacity(0.03)).frame(width: 400, height: 400).blur(radius: 90).offset(x: -60, y: -120)
                    Spacer()
                    Circle().fill(engine.hasActiveExploit ? Color.white.opacity(0.07) : Color.white.opacity(0.01)).frame(width: 300, height: 300).blur(radius: 70).offset(x: 60, y: 120)
                }.ignoresSafeArea()

                VStack(spacing: 40) {
                    Spacer()
                    VStack(spacing: 12) {
                        Image("Sosli_icon")
                            .renderingMode(.template)
                            .resizable()
                            .foregroundColor(engine.hasActiveExploit ? .red : .white)
                            .frame(width: 250, height: 250)
                            .animation(.easeInOut(duration: 0.6), value: engine.hasActiveExploit)
                        Text("SOSLI").font(.system(size: 44, weight: .ultraLight, design: .serif)).foregroundColor(.white).tracking(14)
                        Text("BROWSER").font(.system(size: 10, weight: .light, design: .monospaced)).foregroundColor(.gray).tracking(8)

                        Text(engine.hasActiveExploit ? "STATUS · UNBOUNDED" : "STATUS · RESTRICTED")
                            .font(.system(size: 8, weight: .semibold, design: .monospaced)).foregroundColor(engine.hasActiveExploit ? .white : .gray.opacity(0.4))
                            .padding(.horizontal, 14).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 2).stroke(engine.hasActiveExploit ? Color.white : Color.white.opacity(0.08), lineWidth: 0.5)).padding(.top, 12)
                    }
                    Spacer()
                    VStack(spacing: 16) {
                        Button(action: { displayOptions.toggle() }) {
                            Text("PRIMITIVES").font(.system(size: 12, weight: .light, design: .monospaced)).tracking(2).foregroundColor(.white.opacity(0.5)).frame(maxWidth: .infinity).padding(.vertical, 14).background(Color.white.opacity(0.01)).overlay(RoundedRectangle(cornerRadius: 1).stroke(Color.white.opacity(0.04), lineWidth: 0.5))
                        }.padding(.horizontal, 40)

                        if engine.hasActiveExploit {
                            Button(action: { openBrowser = true }) {
                                Text("LAUNCH BROWSER").font(.system(size: 12, weight: .medium, design: .monospaced)).tracking(2).foregroundColor(.black).frame(maxWidth: .infinity).padding(.vertical, 16).background(Color.white).cornerRadius(1)
                            }
                            .padding(.horizontal, 40)
                        } else {
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                engine.execute()
                            }) {
                                HStack(spacing: 12) {
                                    if engine.isLoading {
                                        ProgressView().tint(.white) // Loading spinner
                                    } else {
                                        Text("BREAK SANDBOX")
                                    }
                                }
                                .font(.system(size: 12, weight: .medium, design: .monospaced)).tracking(2)
                                .foregroundColor(engine.compatible ? .white : .white.opacity(0.15))
                                .frame(maxWidth: .infinity).padding(.vertical, 16)
                                .background(engine.compatible ? Color.white.opacity(0.06) : Color.clear)
                                .overlay(RoundedRectangle(cornerRadius: 1).stroke(engine.compatible ? Color.white.opacity(0.18) : Color.white.opacity(0.03), lineWidth: 0.5))
                            }
                            .disabled(!engine.compatible || engine.isLoading)
                            .padding(.horizontal, 40)
                        }
                    }
                    .padding(.bottom, 40)
                }
            }
            .sheet(isPresented: $displayOptions) { MoreSettingsView(engine: engine).presentationDetents([.large]) }
            // The browser opens at "/" with the in-view tab bar (BROWSER / BOOKMARKS)
            .navigationDestination(isPresented: $openBrowser) { SosliBrowserContainerView(engine: engine) }
            .toolbarColorScheme(.dark, for: .navigationBar)
            .preferredColorScheme(.dark) // force dark: black UI, system text/buttons stay readable
        }
    }
}
