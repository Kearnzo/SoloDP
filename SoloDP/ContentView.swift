import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraModel()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch camera.setupResult {
            case .denied:
                permissionDenied
            case .failed:
                message("No camera available on this device.")
            case .unconfigured:
                ProgressView().tint(.white)
            case .success:
                cameraUI
            }
        }
        .onAppear { camera.requestAccessAndConfigure() }
        .onDisappear { camera.stop() }
    }

    // MARK: Camera UI

    private var cameraUI: some View {
        ZStack {
            CameraPreview(model: camera).ignoresSafeArea()

            // Metering reticle: shows the centre disc we expose for.
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height) * CGFloat(ExposureAnalyzer.discRadiusFraction) * 2
                Circle()
                    .strokeBorder(reticleColor, lineWidth: 2)
                    .frame(width: side, height: side)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea()

            VStack {
                statsPanel
                Spacer()
                controls
            }
            .padding(.horizontal)

            if camera.didSave {
                Text("Saved ✓")
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.green.opacity(0.85), in: Capsule())
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: camera.didSave)
    }

    /// Reticle turns red while the centre is clipping, green when well exposed.
    private var reticleColor: Color {
        if camera.stats.clippedPercent > 2 { return .red }
        if camera.stats.centerLuma > 120 { return .green }
        return .yellow
    }

    // MARK: Live stats (mirrors the user's previous app)

    private var statsPanel: some View {
        VStack(alignment: .leading, spacing: 3) {
            statRow("ISO", String(Int(camera.stats.iso)))
            statRow("Shutter", camera.stats.shutterText)
            statRow("Bias", String(format: "%+.2f EV", camera.stats.bias))
            statRow("Centre luma", "\(camera.stats.centerLuma) / 255")
            statRow("Clipped", String(format: "%.1f%%", camera.stats.clippedPercent),
                    warn: camera.stats.clippedPercent > 2)
            statRow("Centre vs corner", "\(camera.stats.centerLuma) vs \(camera.stats.cornerLuma)")
            if camera.stats.clippedPercent > 2 {
                Text("Centre is blowing out — lower bias or use Manual")
                    .font(.caption2).foregroundStyle(.orange)
            } else if camera.stats.centerLuma < 90 {
                Text("Centre is dark — raise bias / ISO")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(.white)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        .padding(.top, 8)
    }

    private func statRow(_ label: String, _ value: String, warn: Bool = false) -> some View {
        HStack {
            Text(label).foregroundStyle(.white.opacity(0.7))
            Spacer()
            Text(value).foregroundStyle(warn ? .orange : .white)
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 14) {
            Picker("Mode", selection: $camera.exposureMode) {
                ForEach(CameraModel.ExposureMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if camera.exposureMode == .auto {
                slider("Bias", value: $camera.bias,
                       range: camera.minBias...camera.maxBias,
                       format: "%+.2f EV")
                Toggle("Auto-protect highlights", isOn: $camera.protectHighlights)
                    .font(.caption).tint(.green)
            } else {
                slider("ISO", value: $camera.iso,
                       range: camera.minISO...camera.maxISO,
                       format: "%.0f")
                slider("Shutter 1/", value: $camera.shutterDenominator,
                       range: camera.minShutterDenominator...camera.maxShutterDenominator,
                       format: "%.0f")
            }

            Toggle("Manual focus", isOn: $camera.manualFocus)
                .font(.caption).tint(.green)
            if camera.manualFocus {
                slider("Focus", value: $camera.lensPosition, range: 0...1, format: "%.2f")
            }

            HStack(spacing: 10) {
                pillToggle("AE Lock", on: camera.aeLocked) { camera.toggleAELock() }
                pillToggle("Lock WB", on: camera.lockWhiteBalance) {
                    camera.lockWhiteBalance.toggle()
                }
                pillToggle("Torch", on: camera.torchOn) { camera.torchOn.toggle() }
            }

            captureButton
        }
        .padding(12)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
        .padding(.bottom, 6)
    }

    private var captureButton: some View {
        Button(action: camera.capture) {
            ZStack {
                Circle().fill(.white).frame(width: 72, height: 72)
                Circle().strokeBorder(.white.opacity(0.6), lineWidth: 3).frame(width: 84, height: 84)
            }
        }
        .padding(.top, 4)
    }

    private func slider(_ label: String, value: Binding<Float>,
                        range: ClosedRange<Float>, format: String) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(label).font(.caption).foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.white)
            }
            Slider(value: value, in: range).tint(.white)
        }
    }

    private func pillToggle(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption).fontWeight(.medium)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(on ? Color.green.opacity(0.85) : Color.white.opacity(0.15),
                            in: Capsule())
                .foregroundStyle(.white)
        }
    }

    // MARK: Fallback states

    private var permissionDenied: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill").font(.largeTitle)
            Text("Camera access is required").font(.headline)
            Text("Enable camera access for SoloDP in Settings → Privacy → Camera.")
                .font(.subheadline).multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
        .padding()
    }

    private func message(_ text: String) -> some View {
        Text(text).foregroundStyle(.white).padding()
    }
}

#Preview {
    ContentView()
}
