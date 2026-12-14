//
//  InspectorView.swift
//  Optimel
//
//  The settings sidebar on the right of the main window: where files are
//  saved, quality, and compression effort. Everything here is stored in
//  the same user defaults the optimizer reads, so the CLI and extensions
//  see the same settings.
//

import AppKit
import SwiftUI

// MARK: - Output destination

enum SaveDestination: String, CaseIterable, Identifiable {
    case subfolder, custom, ask, alongside, replace
    var id: String { rawValue }

    var title: String {
        switch self {
        case .subfolder: return String(localized: "Optimized folder")
        case .custom: return String(localized: "Custom folder")
        case .ask: return String(localized: "Ask each time")
        case .alongside: return String(localized: "Next to originals")
        case .replace: return String(localized: "Replace originals")
        }
    }
}

// MARK: - Effort

struct EffortLevel: Identifiable, Hashable {
    let value: Int
    let name: String
    let detail: String
    var id: Int { value }

    /// The four named stops on the old 0–6 "Optimization level" slider.
    static let all: [EffortLevel] = [
        EffortLevel(value: 0, name: String(localized: "Fast"),
                    detail: String(localized: "One quick pass. Best for previews and very large batches.")),
        EffortLevel(value: 2, name: String(localized: "Normal"),
                    detail: String(localized: "Balanced. Tries several PNG strategies; well under a second for most images.")),
        EffortLevel(value: 4, name: String(localized: "Extra"),
                    detail: String(localized: "Adds a slow Zopfli pass for PNGs up to 1 MB: typically 2–4% smaller, but 10–40× slower.")),
        EffortLevel(value: 6, name: String(localized: "Insane"),
                    detail: String(localized: "Zopfli on every PNG, up to about 1½ minutes per file. Usually under 1% smaller than Extra.")),
    ]

    static func nearest(to value: Int) -> EffortLevel {
        all.min(by: { abs($0.value - value) < abs($1.value - value) }) ?? all[2]
    }
}

// MARK: - Bridge to the app

/// Things the sidebar needs from the Objective-C side of the app.
@objc public final class InspectorActions: NSObject {
    @objc public var reoptimizeAll: () -> Void = {}
    @objc public var hasFinishedFiles: () -> Bool = { false }
}

/// Becomes true whenever a setting the optimizer uses changes, so the
/// sidebar can offer to re-run files that were done with the old settings.
final class SettingsChangeTracker: ObservableObject {
    @Published var changedSinceLastRun = false
    private var snapshot: [String: String] = [:]
    private var observer: NSObjectProtocol?

    static let watchedKeys = [
        "LossyEnabled", "JpegOptimMaxQuality", "PngMinQuality", "GifQuality", "AvifQuality", "JxlQuality",
        "AdvPngLevel", "MetadataKeepColorProfile", "MetadataKeepCopyright", "MetadataKeepCamera", "MetadataKeepLocation",
        "OutputMode", "OutputFolderLocation", "OutputSubfolderName", "OutputCustomFolder", "OutputSuffix",
    ]

    init() {
        snapshot = Self.current()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if Self.current() != self.snapshot { self.changedSinceLastRun = true }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func markRun() {
        snapshot = Self.current()
        changedSinceLastRun = false
    }

    private static func current() -> [String: String] {
        var d: [String: String] = [:]
        for k in watchedKeys { d[k] = "\(UserDefaults.standard.object(forKey: k) ?? "")" }
        return d
    }
}

// MARK: - View

struct InspectorView: View {
    let actions: InspectorActions
    @StateObject private var tracker = SettingsChangeTracker()

    // Output
    @AppStorage("OutputMode") private var outputMode = "folder"
    @AppStorage("OutputFolderLocation") private var folderLocation = "subfolder"
    @AppStorage("OutputSubfolderName") private var subfolderName = "Optimized"
    @AppStorage("OutputCustomFolder") private var customFolder = ""
    @AppStorage("OutputSuffix") private var suffix = ""
    @AppStorage("CopyUnoptimizedToOutput") private var copyUnoptimized = true

    // Quality
    @AppStorage("LossyEnabled") private var lossy = false
    @AppStorage("JpegOptimMaxQuality") private var jpegQuality = 80
    @AppStorage("PngMinQuality") private var pngQuality = 80
    @AppStorage("GifQuality") private var gifQuality = 80
    @AppStorage("AvifQuality") private var avifQuality = 85
    @AppStorage("JxlQuality") private var jxlQuality = 90

    // Effort
    @AppStorage("AdvPngLevel") private var effort = 4

    // Metadata
    @AppStorage("MetadataKeepColorProfile") private var keepProfile = true
    @AppStorage("MetadataKeepCopyright") private var keepCopyright = true
    @AppStorage("MetadataKeepCamera") private var keepCamera = false
    @AppStorage("MetadataKeepLocation") private var keepLocation = false

    @State private var suffixDraft = ""

    private var destination: Binding<SaveDestination> {
        Binding(
            get: {
                switch outputMode {
                case "replace": return .replace
                case "alongside": return .alongside
                default: return SaveDestination(rawValue: folderLocation) ?? .subfolder
                }
            },
            set: { newValue in
                switch newValue {
                case .replace: outputMode = "replace"
                case .alongside: outputMode = "alongside"
                case .subfolder, .ask:
                    outputMode = "folder"; folderLocation = newValue.rawValue
                case .custom:
                    outputMode = "folder"
                    if customFolder.isEmpty, chooseCustomFolder() == nil {
                        folderLocation = "subfolder" // cancelled
                    } else {
                        folderLocation = "custom"
                    }
                }
            })
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                outputSection
                qualitySection
                effortSection
                metadataSection
            }
            .formStyle(.grouped)

            if tracker.changedSinceLastRun && actions.hasFinishedFiles() {
                reoptimizeBar
            }
        }
        .frame(minWidth: 260, idealWidth: 300)
        .onAppear { suffixDraft = suffix }
    }

    // MARK: Output

    @ViewBuilder private var outputSection: some View {
        Section {
            Picker(String(localized: "Save to"), selection: destination) {
                ForEach(SaveDestination.allCases) { Text($0.title).tag($0) }
            }

            switch destination.wrappedValue {
            case .subfolder:
                TextField(String(localized: "Folder name"), text: $subfolderName)
                    .help(String(localized: "Created inside the folder your images are in, if it doesn't exist yet."))
            case .custom:
                LabeledContent(String(localized: "Folder")) {
                    HStack {
                        Text(customFolder.isEmpty ? String(localized: "None") : (customFolder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button(String(localized: "Choose…")) { _ = chooseCustomFolder() }
                    }
                }
                recentFoldersMenu
            case .ask:
                Text(String(localized: "You'll pick a folder each time you add images."))
                    .font(.callout).foregroundStyle(.secondary)
            case .alongside:
                EmptyView()
            case .replace:
                Label(String(localized: "Originals are replaced. They're moved to the Trash, so you can still get them back."), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if destination.wrappedValue != .replace {
                suffixField
                Toggle(String(localized: "Also copy files that can't be made smaller"), isOn: $copyUnoptimized)
                    .help(String(localized: "Keeps the output folder a complete set you can hand over as-is."))
                Text(previewPath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
            }
        } header: {
            Text(String(localized: "Output"))
        } footer: {
            Text(String(localized: "Hold ⌥ while dropping to choose a folder for just that batch."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var suffixField: some View {
        let history = UserDefaults.standard.stringArray(forKey: "OutputSuffixHistory") ?? []
        return HStack {
            TextField(String(localized: "Suffix"), text: $suffixDraft,
                      prompt: Text(outputMode == "alongside" ? "-min" : String(localized: "none")))
                .onChange(of: suffixDraft) { _, new in
                    // Only write real edits, so a value that came from a
                    // one-off command-line run is never saved.
                    let clean = OutputSettings.sanitizedSuffix(new)
                    if clean != suffix { suffix = clean }
                }
                .onSubmit { OutputSettings.rememberSuffix(suffixDraft, in: .standard) }
            if !history.isEmpty {
                Menu {
                    ForEach(history, id: \.self) { s in
                        Button(s) { suffixDraft = s; OutputSettings.rememberSuffix(s, in: .standard) }
                    }
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(String(localized: "Recent suffixes"))
            }
        }
    }

    @ViewBuilder private var recentFoldersMenu: some View {
        let recent = (UserDefaults.standard.stringArray(forKey: "OutputRecentFolders") ?? []).filter { $0 != customFolder }
        if !recent.isEmpty {
            Menu(String(localized: "Recent folders")) {
                ForEach(recent, id: \.self) { path in
                    Button((path as NSString).abbreviatingWithTildeInPath) {
                        customFolder = path
                        OutputSettings.rememberFolder(URL(fileURLWithPath: path), in: .standard)
                    }
                }
            }
        }
    }

    private var previewPath: String {
        let settings = OutputSettings(from: .standard)
        let source = URL(fileURLWithPath: "/Images/photo.jpg")
        let out = settings.outputURL(forSource: source, batch: nil)
        if destination.wrappedValue == .ask {
            return "…/" + out.lastPathComponent
        }
        if destination.wrappedValue == .custom {
            return (out.path as NSString).abbreviatingWithTildeInPath
        }
        return "photo.jpg → " + out.path.replacingOccurrences(of: "/Images/", with: "")
    }

    @discardableResult
    private func chooseCustomFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Use Folder")
        panel.message = String(localized: "Optimized images will be saved here by default.")
        if !customFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: customFolder) }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        customFolder = url.path
        OutputSettings.rememberFolder(url, in: .standard)
        return url
    }

    // MARK: Quality

    @ViewBuilder private var qualitySection: some View {
        Section {
            Toggle(isOn: $lossy) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Lossy compression"))
                    Text(String(localized: "Much smaller files, but may change how images look."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if lossy {
                QualitySlider(title: "JPEG", value: $jpegQuality, enabledKey: "JpegOptimEnabled")
                QualitySlider(title: "PNG", value: $pngQuality, enabledKey: "OptiPngEnabled")
                QualitySlider(title: "GIF", value: $gifQuality, enabledKey: "GifsicleEnabled")
                QualitySlider(title: "AVIF", value: $avifQuality, enabledKey: "AvifEnabled")
                QualitySlider(title: "JPEG XL", value: $jxlQuality, enabledKey: "JxlEnabled")
            }
        } header: {
            Text(String(localized: "Quality"))
        } footer: {
            if lossy {
                Text(String(localized: "100% keeps that format lossless."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Effort

    @ViewBuilder private var effortSection: some View {
        let selected = EffortLevel.nearest(to: effort)
        Section {
            Picker(String(localized: "Effort"), selection: Binding(get: { selected.value }, set: { effort = $0 })) {
                ForEach(EffortLevel.all) { Text($0.name).tag($0.value) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(selected.detail)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(String(localized: "Compression effort"))
        } footer: {
            Text(String(localized: "Higher effort means smaller files but longer waits. Mostly affects PNG; JPEG, SVG, AVIF and JPEG XL take about the same time at every level."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Metadata

    @ViewBuilder private var metadataSection: some View {
        Section {
            MetadataToggle(isOn: $keepProfile, title: String(localized: "Color profile"),
                           detail: String(localized: "Keeps colors accurate, especially in wide-gamut (Display P3, Adobe RGB) and print work."))
            MetadataToggle(isOn: $keepCopyright, title: String(localized: "Copyright & captions"),
                           detail: String(localized: "Creator, copyright, contact, licensing, titles, captions, keywords and ratings."))
            MetadataToggle(isOn: $keepCamera, title: String(localized: "Camera & capture details"),
                           detail: String(localized: "Camera, lens, exposure settings and the date taken. Serial numbers are always removed."))
            MetadataToggle(isOn: $keepLocation, title: String(localized: "Location"),
                           detail: String(localized: "GPS coordinates and place names. Best removed before publishing."))
        } header: {
            Text(String(localized: "Keep metadata"))
        } footer: {
            Text(String(localized: "Applies to JPEG and PNG. Orientation, resolution (DPI) and HDR gain maps are always kept; thumbnails, edit history and app-private data are always removed."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Re-optimize

    private var reoptimizeBar: some View {
        VStack(spacing: 6) {
            Divider()
            Text(String(localized: "Settings changed since these files were optimized."))
                .font(.caption).foregroundStyle(.secondary)
            Button {
                actions.reoptimizeAll()
                tracker.markRun()
            } label: {
                Text(String(localized: "Re-optimize All")).frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .help(String(localized: "Runs every file in the list again with the current settings. With an output folder, this always starts from the originals."))
        }
        .padding(12)
    }
}

private struct MetadataToggle: View {
    @Binding var isOn: Bool
    let title: String
    let detail: String

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct QualitySlider: View {
    let title: String
    @Binding var value: Int
    let enabledKey: String
    @AppStorage private var enabled: Bool

    init(title: String, value: Binding<Int>, enabledKey: String) {
        self.title = title
        self._value = value
        self.enabledKey = enabledKey
        self._enabled = AppStorage(wrappedValue: true, enabledKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(value >= 100 ? String(localized: "Lossless") : "\(value)%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }), in: 40...100, step: 1)
                .labelsHidden()
        }
        .disabled(!enabled)
        .help(enabled ? "" : String(localized: "\(title) optimization is turned off in Settings."))
    }
}

// MARK: - Factory for Objective-C

@objc public final class InspectorFactory: NSObject {
    @objc public static func makeInspector(actions: InspectorActions) -> NSViewController {
        let controller = NSHostingController(rootView: InspectorView(actions: actions))
        controller.sizingOptions = []
        return controller
    }
}
