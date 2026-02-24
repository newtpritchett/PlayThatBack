import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var recorder = AudioRecorderManager()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                recordingPanel
                Divider()
                savedClipsList
            }
            .navigationTitle("Play That Back")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { recorder.startRecording() }
    }

    // MARK: - Recording Panel

    private var recordingPanel: some View {
        VStack(spacing: 28) {
            bufferProgress
            statusLabel
            saveButton
            recordToggle
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 32)
    }

    private var bufferProgress: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                recordingDot
                Spacer()
                Text(String(format: "%.0f / 30 s buffered", min(recorder.bufferedSeconds, 30)))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(.systemGray5))
                        .frame(height: 10)
                    Capsule()
                        .fill(recorder.isRecording ? Color.red : Color.gray)
                        .frame(
                            width: max(0, geo.size.width * CGFloat(min(recorder.bufferedSeconds, 30) / 30.0)),
                            height: 10
                        )
                        .animation(.linear(duration: 0.2), value: recorder.bufferedSeconds)
                }
            }
            .frame(height: 10)
        }
    }

    private var recordingDot: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(recorder.isRecording ? Color.red : Color.gray)
                .frame(width: 10, height: 10)
            Text(recorder.isRecording ? "RECORDING" : "IDLE")
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .foregroundStyle(recorder.isRecording ? .red : .secondary)
        }
    }

    private var statusLabel: some View {
        Text(recorder.statusMessage)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(minHeight: 40)
            .animation(.default, value: recorder.statusMessage)
    }

    private var saveButton: some View {
        Button(action: presentNamingAlert) {
            ZStack {
                Circle()
                    .fill(saveButtonColor)
                    .frame(width: 130, height: 130)
                    .shadow(color: saveButtonColor.opacity(0.35), radius: 12, y: 6)

                if recorder.isSaving {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(1.6)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.down.to.line.circle.fill")
                            .font(.system(size: 38))
                            .foregroundStyle(.white)
                        Text("SAVE 30s")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!canSave)
    }

    private var recordToggle: some View {
        Button(action: toggleRecording) {
            Label(
                recorder.isRecording ? "Stop Recording" : "Start Recording",
                systemImage: recorder.isRecording ? "stop.circle" : "mic.circle"
            )
            .font(.headline)
            .foregroundStyle(recorder.isRecording ? .red : .blue)
        }
    }

    // MARK: - Saved Files List

    private var savedClipsList: some View {
        List {
            Section("Saved Clips") {
                if recorder.savedFiles.isEmpty {
                    Label("No clips saved yet", systemImage: "waveform")
                        .foregroundStyle(.secondary)
                        .italic()
                } else {
                    ForEach(recorder.savedFiles, id: \.self) { url in
                        fileRow(for: url)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func fileRow(for url: URL) -> some View {
        HStack {
            Image(systemName: "waveform")
                .foregroundStyle(.blue)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .font(.subheadline)
                    .lineLimit(1)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                   let size = attrs[.size] as? Int {
                    Text("\(size / 1024) KB")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            ShareLink(item: url) {
                Image(systemName: "square.and.arrow.up")
                    .foregroundStyle(.blue)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Helpers

    private func presentNamingAlert() {
        let defaultName = recorder.defaultSaveName()

        let alert = UIAlertController(
            title: "Name Your Clip",
            message: ".m4a will be added automatically",
            preferredStyle: .alert
        )

        alert.addTextField { textField in
            textField.text = defaultName
        }

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { _ in
            let name = alert.textFields?.first?.text ?? defaultName
            recorder.saveLastThirtySeconds(named: name)
        })

        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.keyWindow?.rootViewController else { return }

        root.present(alert, animated: true) {
            alert.textFields?.first?.selectAll(nil)
        }
    }

    private func toggleRecording() {
        if recorder.isRecording {
            recorder.stopRecording()
        } else {
            recorder.startRecording()
        }
    }

    private var canSave: Bool {
        !recorder.isSaving && recorder.isRecording && recorder.bufferedSeconds >= 1
    }

    private var saveButtonColor: Color {
        canSave ? .red : .gray
    }
}

#Preview {
    ContentView()
}
