import AVFoundation
import Combine
import Foundation

/// Owns one microphone recording at a time. The composer decides whether the
/// completed temporary file is sent or discarded, which keeps recording and
/// message delivery as two explicit user actions.
@MainActor
final class VoiceMessageRecorder: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle
        case requestingPermission
        case recording
    }

    struct Recording {
        let url: URL
        let duration: TimeInterval
        let bytes: Int
    }

    enum RecorderError: LocalizedError, Equatable {
        case permissionDenied
        case couldNotCreate
        case couldNotStart
        case tooShort
        case cancelled

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "Microphone access is required to record a voice message."
            case .couldNotCreate:
                return "The voice recording could not be created."
            case .couldNotStart:
                return "The microphone could not start recording."
            case .tooShort:
                return "The voice message is too short."
            case .cancelled:
                return nil
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var duration: TimeInterval = 0

    private var recorder: AVAudioRecorder?
    private var durationTask: Task<Void, Never>?
    private var outputURL: URL?

    var isActive: Bool { phase != .idle }
    var isRecording: Bool { phase == .recording }

    func start() async throws {
        guard phase == .idle else { return }
        phase = .requestingPermission
        duration = 0
        let permissionStarted = ContinuousClock.now
        Diagnostics.shared.info("voice-recording", "microphone permission check started")

        let allowed = await Self.requestMicrophoneAccess()
        let permissionMS = Self.milliseconds(since: permissionStarted)
        guard phase == .requestingPermission else {
            Diagnostics.shared.info("voice-recording", "microphone permission check cancelled duration_ms=\(permissionMS)")
            throw RecorderError.cancelled
        }
        guard allowed else {
            phase = .idle
            Diagnostics.shared.warning("voice-recording", "microphone permission denied duration_ms=\(permissionMS)")
            throw RecorderError.permissionDenied
        }
        Diagnostics.shared.info("voice-recording", "microphone permission granted duration_ms=\(permissionMS)")

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parley-voice-\(UUID().uuidString)")
            .appendingPathExtension("m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]

        let audioRecorder: AVAudioRecorder
        do {
            audioRecorder = try AVAudioRecorder(url: url, settings: settings)
        } catch {
            phase = .idle
            Diagnostics.shared.error("voice-recording", "recorder creation failed error=\(error.localizedDescription)")
            throw RecorderError.couldNotCreate
        }

        guard audioRecorder.prepareToRecord(), audioRecorder.record() else {
            audioRecorder.stop()
            try? FileManager.default.removeItem(at: url)
            phase = .idle
            Diagnostics.shared.error("voice-recording", "recorder failed to start")
            throw RecorderError.couldNotStart
        }

        recorder = audioRecorder
        outputURL = url
        phase = .recording
        Diagnostics.shared.info("voice-recording", "recording started")
        startDurationUpdates()
    }

    func finish() throws -> Recording {
        guard phase == .recording, let recorder, let outputURL else {
            throw RecorderError.couldNotStart
        }

        let finalDuration = recorder.currentTime
        recorder.stop()
        durationTask?.cancel()
        durationTask = nil
        self.recorder = nil
        self.outputURL = nil
        phase = .idle
        duration = 0

        guard finalDuration >= 0.25 else {
            try? FileManager.default.removeItem(at: outputURL)
            Diagnostics.shared.info(
                "voice-recording",
                "recording discarded as too short duration_ms=\(Int(finalDuration * 1_000))"
            )
            throw RecorderError.tooShort
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
        let bytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        Diagnostics.shared.info(
            "voice-recording",
            "recording completed duration_ms=\(Int(finalDuration * 1_000)) bytes=\(bytes)"
        )
        return Recording(url: outputURL, duration: finalDuration, bytes: bytes)
    }

    func cancel() {
        guard phase != .idle else { return }
        let elapsed = recorder?.currentTime ?? duration
        recorder?.stop()
        durationTask?.cancel()
        durationTask = nil
        recorder = nil
        if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        outputURL = nil
        phase = .idle
        duration = 0
        Diagnostics.shared.info(
            "voice-recording",
            "recording cancelled duration_ms=\(Int(elapsed * 1_000))"
        )
    }

    static func formattedDuration(_ duration: TimeInterval) -> String {
        let wholeSeconds = max(0, Int(duration))
        return String(format: "%d:%02d", wholeSeconds / 60, wholeSeconds % 60)
    }

    private func startDurationUpdates() {
        durationTask?.cancel()
        durationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.phase == .recording else { return }
                self.duration = self.recorder?.currentTime ?? self.duration
            }
        }
    }

    private nonisolated static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private nonisolated static func milliseconds(since started: ContinuousClock.Instant) -> Int {
        let parts = started.duration(to: .now).components
        return Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
    }
}
