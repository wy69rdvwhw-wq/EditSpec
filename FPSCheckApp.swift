import SwiftUI
import AVKit
import PhotosUI
import UniformTypeIdentifiers

@main
struct FPSCheckApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @State private var showFilePicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var stats: VideoStats?
    @State private var player: AVPlayer?
    @State private var currentFrame: Int = 0
    @State private var selectedTarget: TargetFPS = .fps24
    @State private var isExporting = false
    @State private var exportedURL: URL?
    @State private var showShareSheet = false
    @State private var errorMsg: String?

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                if let s = stats {
                    if let player = player {
                        VideoPlayer(player: player).frame(height: 190).cornerRadius(12).padding(.horizontal)
                        HStack(spacing: 20) {
                            Button("-1 Frame") { stepFrame(-1, fps: s.rawFPS) }.buttonStyle(.bordered)
                            Text("Frame " + String(currentFrame) + " / " + String(s.totalFrames)).font(.caption.monospacedDigit())
                            Button("+1 Frame") { stepFrame(1, fps: s.rawFPS) }.buttonStyle(.bordered)
                        }
                    }
                    List {
                        Section("TikTok Upload Check") {
                            HStack {
                                Image(systemName: s.tiktokSafe ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                    .foregroundColor(s.tiktokSafe ? .green : .orange)
                                Text(s.tiktokNote).font(.subheadline)
                            }
                        }
                        Section("Convert Frame Rate (True CFR)") {
                            Picker("Target FPS", selection: $selectedTarget) {
                                ForEach(TargetFPS.allCases) { fps in Text(fps.rawValue).tag(fps) }
                            }.pickerStyle(.segmented)
                            Button(action: { Task { await runConvert(s.url) } }) {
                                HStack {
                                    Spacer()
                                    if isExporting {
                                        ProgressView().padding(.trailing, 6)
                                        Text("Converting...")
                                    } else {
                                        Image(systemName: "wand.and.stars")
                                        Text("Export & Save (" + selectedTarget.rawValue + ")").fontWeight(.semibold)
                                    }
                                    Spacer()
                                }
                            }.disabled(isExporting).foregroundColor(.blue)
                        }
                        Section("Frame Rate & Cadence") {
                            row("Exact FPS", s.exactFPS, bold: true)
                            row("Total Frames", String(s.totalFrames))
                            row("Frame Mode", s.mode)
                        }
                        Section("Stream Info") {
                            row("File", s.name)
                            row("Codec", s.codec)
                            row("Resolution", s.resolution)
                            row("Duration", s.duration)
                            row("Bitrate", s.bitrate)
                        }
                    }
                } else {
                    Spacer()
                    Image(systemName: "film.stack").font(.system(size: 54)).foregroundColor(.blue)
                    Text(errorMsg ?? "Inspect or convert raw video FPS from Files or Camera Roll")
                        .foregroundColor(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                    Spacer()
                }
                HStack(spacing: 12) {
                    Button(action: { showFilePicker = true }) {
                        Label("Files", systemImage: "folder.fill").font(.headline).frame(maxWidth: .infinity)
                            .padding().background(Color.blue).foregroundColor(.white).cornerRadius(14)
                    }
                    PhotosPicker(selection: $photoItem, matching: .videos) {
                        Label("Photos", systemImage: "photo.fill").font(.headline).frame(maxWidth: .infinity)
                            .padding().background(Color.indigo).foregroundColor(.white).cornerRadius(14)
                    }
                }.padding(.horizontal).padding(.bottom, 8)
            }
            .navigationTitle("EditSpec").preferredColorScheme(.dark)
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.movie, .video, .mpeg4Movie, .quickTimeMovie]) { res in
                if case .success(let url) = res { Task { await loadVideo(url, scoped: true) } }
            }
            .onChange(of: photoItem) { item in
                guard let item else { return }
                Task {
                    if let m = try? await item.loadTransferable(type: VideoFileTransferable.self) {
                        await loadVideo(m.url, scoped: false)
                    }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let exportedURL { ShareSheet(items: [exportedURL]) }
            }
        }
    }

    func stepFrame(_ count: Int, fps: Float) {
        guard let player = player, fps > 0 else { return }
        player.pause()
        player.currentItem?.step(byCount: count)
        currentFrame = max(0, currentFrame + count)
    }

    func row(_ k: String, _ v: String, bold: Bool = false) -> some View {
        HStack {
            Text(k).foregroundColor(.secondary)
            Spacer()
            Text(v).fontWeight(bold ? .bold : .regular).foregroundColor(bold ? .blue : .primary)
        }
    }

    func loadVideo(_ url: URL, scoped: Bool) async {
        do {
            let res = try await VideoEngine.inspect(url: url, isSecurityScoped: scoped)
            await MainActor.run {
                self.currentFrame = 0
                self.player = AVPlayer(url: res.url)
                self.stats = res
            }
        } catch {
            await MainActor.run { self.errorMsg = error.localizedDescription }
        }
    }

    func runConvert(_ url: URL) async {
        await MainActor.run { isExporting = true }
        defer { Task { @MainActor in isExporting = false } }
        do {
            let out = try await VideoEngine.convert(sourceURL: url, target: selectedTarget)
            await MainActor.run {
                self.exportedURL = out
                self.showShareSheet = true
            }
        } catch {
            await MainActor.run { self.errorMsg = error.localizedDescription }
        }
    }
}
