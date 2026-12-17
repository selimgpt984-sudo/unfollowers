import Foundation
import AVFoundation

/// Records a voice note to a temporary m4a file; the bridge converts it for WhatsApp.
@MainActor
final class VoiceRecorder: NSObject, ObservableObject {
    @Published var recording = false
    @Published var seconds = 0
    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private let maxSeconds = 60

    enum RecError: LocalizedError {
        case denied, failed
        var errorDescription: String? {
            switch self {
            case .denied: "Нет доступа к микрофону. Разрешите его в настройках часов."
            case .failed: "Не удалось начать запись."
            }
        }
    }

    func start() async throws {
        guard !recording else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw RecError.denied }
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000]
        let r = try AVAudioRecorder(url: url, settings: settings)
        guard r.record(forDuration: TimeInterval(maxSeconds)) else { throw RecError.failed }
        recorder = r; recording = true; seconds = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seconds += 1
                if self.recorder?.isRecording == false { self.recording = false; self.timer?.invalidate() }
            }
        }
    }

    /// Stops and returns the audio, or nil when nothing usable was recorded (shorter than a second).
    func stop() -> Data? {
        timer?.invalidate(); timer = nil
        guard let r = recorder else { return nil }
        let long = r.currentTime >= 1
        r.stop(); recorder = nil; recording = false
        defer { try? FileManager.default.removeItem(at: r.url) }
        guard long, let d = try? Data(contentsOf: r.url), d.count > 500 else { return nil }
        return d
    }
}
