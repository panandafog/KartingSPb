import AVFoundation

enum RecordedEngineerVoice: String, CaseIterable, Sendable {
    case male = "GigaEdge-ru-2"
    case female = "GigaEdge-ru-1"

    private enum BankError: Error { case missing, invalidIndex, invalidAudio }

    /// Decode before the phone locks. A sample only retains the phrases it actually needs.
    func clips(for sample: String? = nil) async throws -> [String: EngineerClip] {
        let task = Task.detached(priority: .userInitiated) { try decode(sample: sample) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func decode(sample: String?) throws -> [String: EngineerClip] {
        guard let url = Bundle.main.url(forResource: rawValue, withExtension: "m4a"),
              let indexURL = Bundle.main.url(forResource: rawValue, withExtension: "json") else { throw BankError.missing }
        let index = try JSONDecoder().decode([String: [Int]].self, from: Data(contentsOf: indexURL))
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard format.channelCount == 1, format.sampleRate == 24_000, !index.isEmpty else { throw BankError.invalidAudio }
        let keys: Set<String>
        if let sample {
            guard let parts = EngineerClip.fragments(sample, available: { index[$0] != nil }) else { throw BankError.invalidIndex }
            keys = Set(parts.map(\.key))
        } else {
            keys = Set(index.keys)
        }

        // Seeking inside AAC can change the beginning of a clip depending on the preceding
        // packet. Read forward in both paths so a preview sounds just like the same race call.
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 120_000) else { throw BankError.invalidAudio }
        var cursor = 0
        func read(_ count: Int) throws {
            try Task.checkCancellation()
            let frames = AVAudioFrameCount(count)
            try file.read(into: buffer, frameCount: frames)
            guard buffer.frameLength == frames else { throw BankError.invalidAudio }
            cursor += count
        }
        var result: [String: EngineerClip] = [:]
        for key in keys.sorted(by: { (index[$0]?.first ?? 0) < (index[$1]?.first ?? 0) }) {
            guard let region = index[key], region.count == 2, region[0] >= cursor,
                  (1...Int(buffer.frameCapacity)).contains(region[1]), region[0] <= file.length - Int64(region[1]) else {
                throw BankError.invalidIndex
            }
            while cursor < region[0] { try read(min(region[0] - cursor, Int(buffer.frameCapacity))) }
            try read(region[1])
            guard let clip = EngineerClip(buffer) else { throw BankError.invalidAudio }
            result[key] = clip
        }
        return result
    }
}

extension EngineerSettings {
    var recording: RecordedEngineerVoice? {
        language == "ru" ? RecordedEngineerVoice(rawValue: voiceID) : nil
    }

    var playbackRate: Float { recording == nil ? 1 : Float(min(1.3, max(0.7, rate / 0.5))) }
}
