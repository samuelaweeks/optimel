//
//  PreferencesView.swift
//  Optimel
//
//  The Settings window: which tools run, and how files are written.
//  Everything you change while working (output, quality, effort, metadata)
//  lives in the main window's sidebar instead.
//

import AppKit
import SwiftUI

private struct ToolToggle: View {
    let title: String
    let detail: String
    @AppStorage private var isOn: Bool

    init(_ title: String, key: String, default value: Bool = true, detail: String) {
        self.title = title
        self.detail = detail
        self._isOn = AppStorage(wrappedValue: value, key)
    }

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

struct PreferencesView: View {
    @AppStorage("PreservePermissions") private var preservePermissions = true
    @AppStorage("PreserveDates") private var preserveDates = false
    @AppStorage("NodePath") private var customNodePath = ""
    @State private var nodePath: String? = nil
    @State private var nodeSearched = false

    var body: some View {
        Form {
            Section {
                ToolToggle("OxiPNG", key: "OptiPngEnabled",
                           detail: String(localized: "The main PNG optimizer. Lossless."))
                ToolToggle("OxiPNG Zopfli", key: "OxiPngZopfliEnabled",
                           detail: String(localized: "Slow, strongest PNG compression. Runs at Extra and Insane effort."))
                ToolToggle("AdvPNG", key: "AdvPngEnabled",
                           detail: String(localized: "An extra recompression pass. Skipped for animated PNGs and when a color profile is kept."))
                ToolToggle("Pngcrush", key: "PngCrush2Enabled", default: false,
                           detail: String(localized: "Older optimizer that rarely beats OxiPNG. Slows things down."))
            } header: {
                Text("PNG")
            }

            Section {
                ToolToggle("Jpegli", key: "JpegTranEnabled",
                           detail: String(localized: "Google's Jpegli: lossless, progressive re-encoding."))
                ToolToggle("Jpegoptim", key: "JpegOptimEnabled",
                           detail: String(localized: "Lossless optimization, plus re-compression when lossy is on."))
            } header: {
                Text("JPEG")
            }

            Section {
                ToolToggle("Gifsicle", key: "GifsicleEnabled",
                           detail: String(localized: "GIF optimization, including animations."))
                ToolToggle("AVIF", key: "AvifEnabled",
                           detail: String(localized: "Re-encodes with libavif. Lossless unless lossy is on."))
                ToolToggle("JPEG XL", key: "JxlEnabled",
                           detail: String(localized: "Lossless recompression with libjxl."))
                ToolToggle("WebP", key: "WebPEnabled",
                           detail: String(localized: "Re-encodes lossless WebP at maximum effort. Lossy WebP is left alone."))
                ToolToggle("SVGO", key: "SvgoEnabled", default: false,
                           detail: String(localized: "Cleans up SVG markup. Needs Node.js."))
                nodeRow
            } header: {
                Text(String(localized: "Other formats"))
            }

            Section {
                Toggle(isOn: $preservePermissions) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Preserve file permissions, attributes and hard links"))
                        Text(String(localized: "Saving to network drives is faster with this off."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(String(localized: "Preserve creation and modification dates"), isOn: $preserveDates)
            } header: {
                Text(String(localized: "Saving"))
            } footer: {
                Text(String(localized: "Output folder, quality, effort and metadata are in the main window's sidebar (View ▸ Show Settings Sidebar)."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 520, idealHeight: 640)
        .task { await findNode() }
    }

    @ViewBuilder private var nodeRow: some View {
        LabeledContent(String(localized: "Node.js")) {
            HStack {
                if !nodeSearched {
                    ProgressView().controlSize(.small)
                } else if let nodePath {
                    Text((nodePath as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                } else {
                    Label(String(localized: "Not found"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Button(String(localized: "Choose…")) { chooseNode() }
                if !customNodePath.isEmpty {
                    Button(String(localized: "Reset")) {
                        customNodePath = ""
                        Task { await findNode() }
                    }
                }
            }
        }
        .help(String(localized: "Found automatically in Homebrew, MacPorts, nvm, Volta, fnm, asdf, mise and your shell's PATH."))
    }

    private func findNode() async {
        nodeSearched = false
        IONodePathReset()
        nodePath = await Task.detached(priority: .utility) { IONodePath() }.value
        nodeSearched = true
    }

    private func chooseNode() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.message = String(localized: "Choose the node executable.")
        panel.directoryURL = URL(fileURLWithPath: "/usr/local/bin")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        customNodePath = url.path
        Task { await findNode() }
    }
}

extension InspectorFactory {
    @objc public static func makePreferences() -> NSViewController {
        NSHostingController(rootView: PreferencesView())
    }
}
