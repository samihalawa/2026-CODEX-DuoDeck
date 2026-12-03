import SwiftUI
import DuoDeckHostCore
import StreamProtocol

/// Settings › Streaming (HostSettingsWindow): Quality (Smooth, Balanced, Crisp, Custom; Custom reveals
/// Frame rate, Bitrate, Resolution and Prioritize speed in the same section), Sound, and Display (the
/// Mac display, and Fit display to the device with its status and Try Again).
struct StreamingPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    /// Custom picked while the values still match a preset: the custom rows stay open.
    @State private var customPicked = false
    @State private var retrying = false

    private var preset: DuoDeckStreamingPreset? { DuoDeckStreamingPreset.current(in: settings.config) }
    private var custom: Bool { customPicked || preset == nil }

    var body: some View {
        let snapshot = model.coordinator?.status.snapshot ?? HostStatusSnapshot()
        Form {
            Section {
                Picker(selection: profile) {
                    ForEach(DuoDeckStreamingPreset.allCases) { preset in
                        Text(preset.title).tag(preset.rawValue)
                    }
                    Text("Custom").tag("custom")
                } label: {
                    Text("Quality")
                    Text(selectedDescription)
                }
                if custom {
                    Picker("Frame rate", selection: $settings.config.maxFPS) {
                        Text("60 fps").tag(60)
                        Text("120 fps").tag(120)
                    }
                    Picker("Bitrate", selection: $settings.config.bitrate) {
                        ForEach(QualityPreset.allCases) { Text(bitrateTitle($0.rawValue)).tag($0.rawValue) }
                        if QualityPreset(rawValue: settings.config.bitrate) == nil {
                            Text(bitrateTitle(settings.config.bitrate)).tag(settings.config.bitrate)
                        }
                    }
                    Picker("Resolution", selection: $settings.config.captureScale) {
                        Text("Standard").tag(CGFloat(1))
                        Text("Retina").tag(CGFloat(2))
                    }
                    Toggle("Prioritize speed", isOn: $settings.config.prioritizeSpeed)
                }
                if snapshot.softwareEncoder {
                    Warning(snapshot.hardwareEncoderStuck
                            ? "The hardware encoder is unavailable. Using software up to 60 fps at Standard resolution. Restart your Mac to try the hardware encoder again."
                            : "Using software up to 60 fps at Standard resolution while the hardware encoder is busy. DuoDeck Host returns to hardware automatically.")
                }
            } header: {
                Text("Quality")
            } footer: {
                Footnote(custom
                         ? "Higher frame rates and resolutions need a faster connection. Prioritizing speed reduces latency with a softer picture. \(QualityPreset.fastLinkNote)"
                         : "Settings apply immediately. Your Mac may restart the current stream briefly.")
            }

            Section {
                Toggle(isOn: $settings.config.sendAudio) {
                    Text("Send Mac sound")
                    Text("Plays the streamed app’s sound on your devices. Your Mac keeps playing it too.")
                }
                if settings.config.sendAudio, let problem = snapshot.audio?.problem {
                    Warning("DuoDeck Host \(problem). The picture is unaffected.")
                }
            } header: {
                Text("Sound")
            }

            Section {
                Picker("Mac display", selection: displayModeBinding) {
                    ForEach(model.coordinator?.displayResolutionOptions ?? defaultDisplayOptions) { opt in
                        Text(displayOptionTitle(opt)).tag(opt.id)
                    }
                }
                if settings.config.displayMode != nil {
                    HStack {
                        Spacer()
                        Button("Restore Mac Default") { settings.config.displayMode = nil }
                    }
                }
                Toggle(isOn: $settings.config.virtualDisplay) {
                    Text("Fit display to the device")
                    Text("The window you pick moves to an invisible display made for your device, so it keeps updating when other windows cover it and text is drawn at your device’s scale. It comes back when you stop streaming or quit DuoDeck Host.")
                }
                .disabled(snapshot.virtualDisplayAPIMissing)
                if let line = fitStatus(snapshot) {
                    LabeledContent {
                        if canRetry(snapshot) {
                            Button("Try Again") {
                                retrying = true
                                Task { @MainActor in
                                    await model.coordinator?.retryVirtualDisplay()
                                    retrying = false
                                }
                            }
                            .disabled(retrying || model.coordinator == nil)
                        }
                    } label: {
                        Label(line, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                if settings.config.virtualDisplay, let failure = snapshot.lastStageFailure {
                    Text("The last window was streamed where it is: \(failure)").foregroundStyle(.secondary)
                }
            } header: {
                Text("Display")
            } footer: {
                Footnote("The Mac display changes this Mac’s resolution while streaming and goes back when every device disconnects or DuoDeck Host quits.")
            }
        }
    }

    private var selectedDescription: String {
        if !custom, let preset { return preset.detail }
        return "\(settings.config.maxFPS) fps · \(bitrateTitle(settings.config.bitrate)) · \(settings.config.captureScale >= 2 ? "Retina" : "Standard")"
    }

    private var profile: Binding<String> {
        Binding(get: { custom ? "custom" : (preset?.rawValue ?? "custom") },
                set: { value in
                    if let preset = DuoDeckStreamingPreset(rawValue: value) {
                        customPicked = false
                        settings.config = preset.applying(to: settings.config)
                    } else {
                        customPicked = true
                    }
                })
    }

    /// Why Fit display to the device cannot work now, in the row; nil while it can.
    private func fitStatus(_ s: HostStatusSnapshot) -> String? {
        if s.virtualDisplayAPIMissing, let problem = s.virtualDisplayProblem {
            return "Not available on this version of macOS: \(problem)"
        }
        guard settings.config.virtualDisplay else { return nil }
        let sr = model.permissions.screenRecording, ax = model.permissions.accessibility
        if !sr && !ax { return "Needs Screen Recording and Accessibility" }
        if !ax { return "Needs Accessibility" }
        if !sr { return "Needs Screen Recording" }
        if let problem = s.virtualDisplayProblem { return "Off for this session: \(problem)" }
        return nil
    }

    /// A run-level disable (the system removed the display too often) can be retried; a missing
    /// API or permission cannot.
    private func canRetry(_ s: HostStatusSnapshot) -> Bool {
        s.virtualDisplayProblem != nil && !s.virtualDisplayAPIMissing && model.permissions.allGranted
    }

    private var displayModeBinding: Binding<String> {
        Binding(get: { settings.config.displayMode ?? "native" },
                set: { value in
                    settings.config.displayMode = (value == "native" || value.isEmpty) ? nil : value
                })
    }

    private var defaultDisplayOptions: [DisplayResolutionOption] {
        [DisplayResolutionOption(id: "native", label: "Default", detail: nil, isVertical: false, isDefault: true)]
    }

    private func displayOptionTitle(_ opt: DisplayResolutionOption) -> String {
        if let detail = opt.detail, !detail.isEmpty {
            return "\(opt.label) (\(detail))"
        }
        return opt.label
    }
}
