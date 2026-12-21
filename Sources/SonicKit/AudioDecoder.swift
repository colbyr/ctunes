import Accelerate
import AVFAudio

public enum SonicError: Error, Equatable {
    /// Longer than the decoder's limit: an audiobook chapter or an
    /// hour-long mix, which would hold hundreds of megabytes of samples.
    case tooLong(seconds: Double)
    case unreadable
}

/// A file as the analysis reads it: 16 kHz mono, with the loudness of the
/// original channels measured on the way through.
public struct DecodedAudio: Sendable {
    public var samples: [Float]
    public var sampleRate: Double
    /// Integrated loudness in LUFS; nil for silence or under half a second.
    public var loudness: Double?

    public var duration: Double { Double(samples.count) / sampleRate }

    public init(samples: [Float], sampleRate: Double = AudioDecoder.analysisRate, loudness: Double? = nil) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.loudness = loudness
    }
}

public enum AudioDecoder {
    /// Everything downstream (tempo, key, edges) reads this rate. 8 kHz of
    /// bandwidth holds every fundamental and the onsets, and a four-minute
    /// track is 15 MB of floats.
    public static let analysisRate: Double = 16_000

    /// Any file AVFoundation opens: FLAC, MP3, AAC or ALAC in MP4, WAV.
    public static func decode(_ url: URL, limit: TimeInterval = 20 * 60) throws -> DecodedAudio {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw SonicError.unreadable }
        let format = file.processingFormat
        let seconds = Double(file.length) / format.sampleRate
        guard seconds <= limit else { throw SonicError.tooLong(seconds: seconds) }

        let channelCount = Int(format.channelCount)
        let chunk: AVAudioFrameCount = 32_768
        guard channelCount > 0,
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              let monoFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false
              ),
              let outFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32, sampleRate: analysisRate, channels: 1, interleaved: false
              ),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: chunk),
              let converter = AVAudioConverter(from: monoFormat, to: outFormat)
        else { throw SonicError.unreadable }

        let outCapacity = AVAudioFrameCount(Double(chunk) * analysisRate / format.sampleRate) + 1_024
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else {
            throw SonicError.unreadable
        }

        var meter = LoudnessMeter(sampleRate: format.sampleRate, channelCount: min(channelCount, 2))
        var samples: [Float] = []
        samples.reserveCapacity(Int(seconds * analysisRate) + 1_024)

        // The converter pulls its input; each pass hands it one chunk and
        // then says there is no more for now, or for good at the end.
        func convert(_ source: AVAudioPCMBuffer?) throws {
            let feed = Feed(source)
            while true {
                var error: NSError?
                let status = converter.convert(to: output, error: &error) { _, inputStatus in
                    feed.next(inputStatus)
                }
                if status == .error { throw SonicError.unreadable }
                if output.frameLength > 0, let data = output.floatChannelData {
                    samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
                }
                if status != .haveData || output.frameLength == 0 { return }
            }
        }

        while file.framePosition < file.length {
            input.frameLength = 0
            do { try file.read(into: input, frameCount: chunk) } catch {
                // An MP3 whose header counts a frame more than it holds
                // throws for that one, with the rest already in `input`.
                // Only a file that stops short of its end is unreadable.
                guard Double(file.length - file.framePosition) < format.sampleRate else { throw SonicError.unreadable }
            }
            let frames = Int(input.frameLength)
            guard frames > 0, let channels = input.floatChannelData, let mixed = mono.floatChannelData else { break }

            meter.process((0..<min(channelCount, 2)).map { UnsafeBufferPointer(start: channels[$0], count: frames) })

            let target = UnsafeMutableBufferPointer(start: mixed[0], count: frames)
            _ = target.update(fromContentsOf: UnsafeBufferPointer(start: channels[0], count: frames))
            for channel in 1..<channelCount {
                vDSP_vadd(target.baseAddress!, 1, channels[channel], 1, target.baseAddress!, 1, vDSP_Length(frames))
            }
            if channelCount > 1 {
                var scale = 1 / Float(channelCount)
                vDSP_vsmul(target.baseAddress!, 1, &scale, target.baseAddress!, 1, vDSP_Length(frames))
            }
            mono.frameLength = AVAudioFrameCount(frames)
            try convert(mono)
        }
        try convert(nil)

        return DecodedAudio(samples: samples, loudness: meter.integrated)
    }
}

/// One chunk for the converter's input block, handed over once. A class
/// because the block is escaping in the API's eyes and can't capture a
/// local `var`.
private final class Feed: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    private let isEnd: Bool

    init(_ buffer: AVAudioPCMBuffer?) {
        self.buffer = buffer
        isEnd = buffer == nil
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if let buffer {
            self.buffer = nil
            status.pointee = .haveData
            return buffer
        }
        status.pointee = isEnd ? .endOfStream : .noDataNow
        return nil
    }
}
