import Foundation
import Testing
@testable import Parley

@Suite("Voice message recorder")
struct VoiceMessageRecorderTests {
    @Test("Formats elapsed recording time")
    func formatsElapsedTime() async {
        await MainActor.run {
            #expect(VoiceMessageRecorder.formattedDuration(0) == "0:00")
            #expect(VoiceMessageRecorder.formattedDuration(9.8) == "0:09")
            #expect(VoiceMessageRecorder.formattedDuration(65) == "1:05")
            #expect(VoiceMessageRecorder.formattedDuration(-1) == "0:00")
        }
    }

    @Test("M4A files use the audio upload path")
    func m4aIsAudio() {
        let url = URL(fileURLWithPath: "/tmp/voice-message.m4a")
        #expect(MediaSendKind.infer(from: url) == .audio)
    }
}
