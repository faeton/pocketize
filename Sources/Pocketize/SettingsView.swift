import SwiftUI

struct SettingsView: View {
    @AppStorage(SettingsKey.resolution) private var resolution: Resolution = .hd1080
    @AppStorage(SettingsKey.codec) private var codec: Codec = .hevc
    @AppStorage(SettingsKey.quality) private var quality: Quality = .balanced
    @AppStorage(SettingsKey.hardware) private var hardware = FFmpegTools.isAppleSilicon
    @AppStorage(SettingsKey.photoSize) private var photoSize: PhotoSize = .px2048
    @AppStorage(SettingsKey.outputMode) private var outputMode: OutputMode = .automatic
    @AppStorage(SettingsKey.subfolderName) private var subfolderName = EncodeSettings.defaultSubfolder
    @AppStorage(SettingsKey.suffix) private var suffix = EncodeSettings.defaultSuffix
    @AppStorage(SettingsKey.quitWhenDone) private var quitWhenDone = true
    @ObservedObject private var quickAction = QuickAction.shared

    private func example(inSubfolder: Bool) -> String {
        let src = URL(fileURLWithPath: "/Trip/GX010042.MP4")
        return EncodeSettings.current.outputURL(for: src, kind: .video, inSubfolder: inSubfolder)
            .path.replacingOccurrences(of: "/Trip/", with: "")
    }

    private var examples: [(String, String)] {
        switch outputMode {
        case .automatic:
            [("A few files", example(inSubfolder: false)),
             ("\(EncodeSettings.automaticSubfolderThreshold)+ in a folder", example(inSubfolder: true))]
        case .subfolder: [("Example", example(inSubfolder: true))]
        case .sameFolder: [("Example", example(inSubfolder: false))]
        }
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
                Picker(selection: $outputMode) {
                    ForEach(OutputMode.allCases) { Text($0.label).tag($0) }
                } label: {
                    Text("Save")
                    if outputMode == .automatic {
                        Text("Next to the original, or in a subfolder when its folder has \(EncodeSettings.automaticSubfolderThreshold) or more photos and videos.")
                    }
                }
                if outputMode != .sameFolder {
                    TextField("Folder name", text: $subfolderName)
                }
                TextField(text: $suffix, prompt: Text("none")) {
                    Text("Filename suffix")
                    if outputMode != .subfolder {
                        Text("Can be empty in the subfolder; next to the original it falls back to \(EncodeSettings.defaultSuffix).")
                    }
                }
                ForEach(examples, id: \.0) { label, path in
                    LabeledContent(label) {
                        Text(path)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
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
