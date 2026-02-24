import AVFoundation
import Combine

class AudioRecorderManager: NSObject, ObservableObject {

    // MARK: - Published state

    @Published private(set) var isRecording = false
    @Published private(set) var isSaving = false
    @Published private(set) var statusMessage = "Tap 'Start Recording' to begin"
    @Published private(set) var bufferedSeconds: Double = 0
    @Published private(set) var savedFiles: [URL] = []

    // MARK: - Private

    private var audioEngine = AVAudioEngine()
    private var inputFormat: AVAudioFormat?

    /// Circular buffer – only touched on bufferQueue
    private var audioBuffers: [AVAudioPCMBuffer] = []
    private var totalBufferedDuration: Double = 0
    private let maxDuration: Double = 30.0

    private let bufferQueue = DispatchQueue(label: "com.playthatback.buffer", qos: .userInteractive)

    // MARK: - Init / Deinit

    override init() {
        super.init()
        setupNotifications()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Public Interface

    func startRecording() {
        guard !isRecording else { return }

        switch AVAudioApplication.shared.recordPermission {
        case .undetermined:
            AVAudioApplication.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.startRecording()
                    } else {
                        self?.setStatus("Microphone access denied. Enable in Settings.")
                    }
                }
            }
        case .denied:
            setStatus("Microphone access denied. Enable in Settings.")
        case .granted:
            beginRecording()
        @unknown default:
            beginRecording()
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        teardownEngine()
        bufferQueue.async { [weak self] in
            self?.audioBuffers.removeAll()
            self?.totalBufferedDuration = 0
            DispatchQueue.main.async {
                self?.isRecording = false
                self?.bufferedSeconds = 0
                self?.statusMessage = "Tap 'Start Recording' to begin"
            }
        }
    }

    func defaultSaveName() -> String {
        "clip_\(dateStamp())"
    }

    func saveLastThirtySeconds(named fileName: String) {
        guard isRecording, !isSaving else { return }

        let sanitized = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = sanitized.isEmpty ? defaultSaveName() : sanitized

        DispatchQueue.main.async {
            self.isSaving = true
            self.statusMessage = "Saving…"
        }

        bufferQueue.async { [weak self] in
            guard let self,
                  let format = self.inputFormat,
                  !self.audioBuffers.isEmpty else {
                DispatchQueue.main.async {
                    self?.isSaving = false
                    self?.statusMessage = "Nothing to save yet"
                }
                return
            }

            // Snapshot the buffer and trim to ≤ 30 s
            var buffers = self.audioBuffers
            var duration = self.totalBufferedDuration
            while duration > self.maxDuration, buffers.count > 1 {
                let removed = buffers.removeFirst()
                duration -= Double(removed.frameLength) / format.sampleRate
            }

            self.performSave(buffers: buffers, format: format, fileName: name)
        }
    }

    // MARK: - Private: Recording Setup

    private func beginRecording() {
        do {
            try configureAudioSession()
            try setupAndStartEngine()
        } catch {
            setStatus("Failed to start: \(error.localizedDescription)")
        }
    }

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    private func setupAndStartEngine() throws {
        audioEngine = AVAudioEngine()
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        inputFormat = format

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.appendBuffer(buffer, format: format)
        }

        audioEngine.prepare()
        try audioEngine.start()

        DispatchQueue.main.async {
            self.isRecording = true
            self.statusMessage = "Recording…"
        }
    }

    private func teardownEngine() {
        guard audioEngine.isRunning else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
    }

    // MARK: - Private: Buffer Management

    private func appendBuffer(_ buffer: AVAudioPCMBuffer, format: AVAudioFormat) {
        guard let copy = buffer.deepCopy() else { return }
        let duration = Double(buffer.frameLength) / format.sampleRate

        bufferQueue.async { [weak self] in
            guard let self else { return }
            self.audioBuffers.append(copy)
            self.totalBufferedDuration += duration

            // Keep a rolling window of maxDuration + 1 s headroom
            while self.totalBufferedDuration > self.maxDuration + 1.0,
                  self.audioBuffers.count > 1 {
                let oldest = self.audioBuffers.removeFirst()
                self.totalBufferedDuration -= Double(oldest.frameLength) / format.sampleRate
            }

            let display = min(self.totalBufferedDuration, self.maxDuration)
            DispatchQueue.main.async { self.bufferedSeconds = display }
        }
    }

    // MARK: - Private: Save Pipeline

    private func performSave(buffers: [AVAudioPCMBuffer], format: AVAudioFormat, fileName: String) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".caf")

        do {
            let file = try AVAudioFile(forWriting: tempURL, settings: format.settings)
            for buffer in buffers { try file.write(from: buffer) }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            finishSave(outputURL: nil, error: error)
            return
        }

        let outputURL = documentsDirectory
            .appendingPathComponent(fileName + ".m4a")

        exportToAAC(from: tempURL, to: outputURL) { [weak self] error in
            try? FileManager.default.removeItem(at: tempURL)
            self?.finishSave(outputURL: error == nil ? outputURL : nil, error: error)
        }
    }

    private func exportToAAC(from src: URL, to dst: URL, completion: @escaping (Error?) -> Void) {
        let asset = AVURLAsset(url: src)
        guard let session = AVAssetExportSession(asset: asset,
                                                 presetName: AVAssetExportPresetAppleM4A) else {
            completion(RecordingError.exportSetupFailed)
            return
        }
        session.outputURL = dst
        session.outputFileType = .m4a
        session.exportAsynchronously {
            completion(session.status == .completed ? nil : (session.error ?? RecordingError.exportFailed))
        }
    }

    private func finishSave(outputURL: URL?, error: Error?) {
        DispatchQueue.main.async {
            self.isSaving = false
            if let error {
                self.statusMessage = "Save failed: \(error.localizedDescription)"
            } else if let url = outputURL {
                self.savedFiles.insert(url, at: 0)
                self.statusMessage = "Saved \(url.lastPathComponent)"
            }
        }
    }

    // MARK: - Private: Notifications

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification, object: nil)

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleEngineConfigChange(_:)),
            name: .AVAudioEngineConfigurationChange, object: nil)
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

        switch type {
        case .began:
            setStatus("Interrupted — will resume")
        case .ended:
            let opts = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if AVAudioSession.InterruptionOptions(rawValue: opts).contains(.shouldResume),
               isRecording {
                try? audioEngine.start()
                setStatus("Recording…")
            }
        @unknown default:
            break
        }
    }

    @objc private func handleEngineConfigChange(_ notification: Notification) {
        guard isRecording else { return }
        teardownEngine()
        try? setupAndStartEngine()
    }

    // MARK: - Helpers

    private func setStatus(_ msg: String) {
        DispatchQueue.main.async { self.statusMessage = msg }
    }

    private var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private func dateStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f.string(from: Date())
    }

    // MARK: - Errors

    enum RecordingError: LocalizedError {
        case exportSetupFailed, exportFailed
        var errorDescription: String? {
            switch self {
            case .exportSetupFailed: return "Could not create export session"
            case .exportFailed: return "Export completed with unknown error"
            }
        }
    }
}

// MARK: - AVAudioPCMBuffer Deep Copy

private extension AVAudioPCMBuffer {
    func deepCopy() -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format,
                                          frameCapacity: frameCapacity) else { return nil }
        copy.frameLength = frameLength

        if let src = floatChannelData, let dst = copy.floatChannelData {
            for ch in 0..<Int(format.channelCount) {
                memcpy(dst[ch], src[ch], Int(frameLength) * MemoryLayout<Float>.size)
            }
        }
        return copy
    }
}
