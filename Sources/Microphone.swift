import AVFoundation

final class Microphone {
    // Each recording gets its own engine, released on stop. A long-lived engine
    // keeps its input unit alive after stopping, which holds Bluetooth headsets in
    // low-quality call mode, muffling all other audio until Parra quits.
    private var engine: AVAudioEngine?

    func start(onChunk: @escaping (Data, CGFloat) -> Void) throws {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        guard source.channelCount > 0, source.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: target) else {
            throw VoiceFailure("Microphone unavailable")
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: source) { buffer, _ in
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16_000 / source.sampleRate)) + 32
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            let status = converter.convert(to: output, error: nil) { _, outStatus in
                outStatus.pointee = supplied ? .noDataNow : .haveData
                defer { supplied = true }
                return supplied ? nil : buffer
            }
            guard status != .error, let samples = output.int16ChannelData?.pointee, output.frameLength > 0 else { return }
            let count = Int(output.frameLength)
            var squares = 0.0
            for index in 0..<count {
                let sample = Double(samples[index]) / 32_768
                squares += sample * sample
            }
            let level = min(1, sqrt(squares / Double(count)) * 7)
            let data = Data(bytes: samples, count: count * MemoryLayout<Int16>.size)
            DispatchQueue.main.async { onChunk(data, level) }
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
    }

    func stop() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
    }
}
