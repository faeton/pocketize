import SwiftUI

struct SettingsView: View {
    @AppStorage(SettingsKey.resolution) private var resolution: Resolution = .hd1080
    @AppStorage(SettingsKey.codec) private var codec: Codec = .h264
    @AppStorage(SettingsKey.quality) private var quality: Quality = .balanced
    @AppStorage(SettingsKey.hardware) private var hardware = false
    @AppStorage(SettingsKey.photoSize) private var photoSize: PhotoSize = .px4032
    @AppStorage(SettingsKey.outputMode) private var outputMode: OutputMode = .subfolder
    @AppStorage(SettingsKey.subfolderName) private var subfolderName = EncodeSettings.defaultSubfolder
    @AppStorage(SettingsKey.suffix) private var suffix = EncodeSettings.defaultSuffix
    @AppStorage(SettingsKey.quitWhenDone) private var quitWhenDone = true
    @ObservedObject private var quickAction = QuickAction.shared

    private var example: String {
        let s = EncodeSettings.current
        let src = URL(fileURLWithPath: "/Trip/GX010042.MP4")
        let out = s.outputURL(for: src, kind: .video)
        return out.path.replacingOccurrences(of: "/Trip/", with: "")
    }

    var body: some View {
        TabView {
            general
                .tabItem { Label("General", systemImage: "gearshape") }
            videos
                .tabItem { Label("Videos", systemImage: "film") }
            photos
                .tabItem { Label("Photos", systemImage: "photo") }
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var general: some View {
        Form {
            Section {
                Picker("Quality", selection: $quality) {
                    ForEach(Quality.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section("Output") {
                Picker("Save", selection: $outputMode) {
                    ForEach(OutputMode.allCases) { Text($0.label).tag($0) }
                }
                if outputMode == .subfolder {
                    TextField("Folder name", text: $subfolderName)
                }
                TextField("Filename suffix", text: $suffix)
                LabeledContent("Example") {
                    Text(example)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            Section("Finder") {
                LabeledContent {
                    if quickAction.isInstalled {
                        Button("Remove") { try? quickAction.uninstall() }
                    } else {
                        Button("Install") { quickAction.installInteractively() }
                            .disabled(!quickAction.isAvailable)
                    }
                } label: {
                    Text("Quick Action")
                    Text(quickAction.isInstalled
                         ? "Right-click › Quick Actions › Optimize for iPhone"
                         : "Adds Optimize for iPhone to Finder's right-click menu")
                }
                Toggle(isOn: $quitWhenDone) {
                    Text("Quit when finished")
                    Text("Only when started from Finder, and only if everything succeeded.")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { quickAction.refresh() }
    }

    private var videos: some View {
        Form {
            Section {
                Picker("Resolution", selection: $resolution) {
                    ForEach(Resolution.allCases) { Text($0.label).tag($0) }
                }
                Picker("Codec", selection: $codec) {
                    ForEach(Codec.allCases) { Text($0.label).tag($0) }
                }
                Toggle(isOn: $hardware) {
                    Text("Hardware encoding")
                    Text("Several times faster using the Apple media engine; files are somewhat larger at the same quality.")
                }
            } footer: {
                Text("Videos are scaled to fit the resolution and never upscaled. Audio is kept as AAC. Requires ffmpeg.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var photos: some View {
        Form {
            Section {
                Picker("Size", selection: $photoSize) {
                    ForEach(PhotoSize.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("Photos are saved as HEIC with their EXIF and location data. RAW files are developed with macOS's built-in RAW support.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
