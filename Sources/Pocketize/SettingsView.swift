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

    private var example: String {
        let s = EncodeSettings.current
        let src = URL(fileURLWithPath: "/Trip/GX010042.MP4")
        let out = s.outputURL(for: src, kind: .video)
        return out.path.replacingOccurrences(of: "/Trip/", with: "")
    }

    var body: some View {
        Form {
            Section {
                Picker("Quality", selection: $quality) {
                    ForEach(Quality.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section("Videos") {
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
            }

            Section("Photos") {
                Picker("Size", selection: $photoSize) {
                    ForEach(PhotoSize.allCases) { Text($0.label).tag($0) }
                }
                Text("Photos are saved as HEIC with their EXIF and location data. RAW files are developed with macOS's built-in RAW support.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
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

            Section {
                Toggle(isOn: $quitWhenDone) {
                    Text("Quit when finished")
                    Text("Only when started from Finder, and only if everything succeeded.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
