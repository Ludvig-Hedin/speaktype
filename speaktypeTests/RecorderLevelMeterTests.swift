import AVFoundation
import XCTest
@testable import speaktype

/// The recorder pill's waveform reads the level from each microphone buffer. A MacBook's
/// built-in mic sends three channels as separate buffers; the meter used to fail on those
/// without a sound and the waveform stayed a row of dots.
final class RecorderLevelMeterTests: XCTestCase {
    private func sampleBuffer(channels: Int, interleaved: Bool, amplitude: Float) throws -> CMSampleBuffer {
        // More than two channels needs an explicit layout, like the built-in mic's discrete array.
        let layout = try XCTUnwrap(AVAudioChannelLayout(
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(channels)))
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: interleaved, channelLayout: layout)
        let frames: AVAudioFrameCount = 1024
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        pcm.frameLength = frames
        let buffers = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        for buffer in buffers {
            let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            for i in 0..<count { samples[i] = amplitude * sin(Float(i) * 0.3) }
        }
        var description: CMAudioFormatDescription?
        XCTAssertEqual(CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: format.streamDescription, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description), noErr)
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        XCTAssertEqual(CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: description, sampleCount: CMItemCount(frames), sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
        let result = try XCTUnwrap(sample)
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(
            result, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
            bufferList: pcm.audioBufferList), noErr)
        return result
    }

    private func level(after metering: () -> Void, of service: AudioRecordingService) -> Float {
        metering()
        let published = expectation(description: "level published")
        DispatchQueue.main.async { published.fulfill() }
        wait(for: [published], timeout: 1)
        return service.audioLevel
    }

    func testThreeChannelBuiltInMicMovesTheWaveform() throws {
        let service = AudioRecordingService()
        let buffer = try sampleBuffer(channels: 3, interleaved: false, amplitude: 0.3)
        // The root cause: the old one-buffer read fails on this mic.
        var single = AudioBufferList()
        var block: CMBlockBuffer?
        XCTAssertNotEqual(CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            buffer, bufferListSizeNeededOut: nil, bufferListOut: &single,
            bufferListSize: MemoryLayout<AudioBufferList>.size, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &block), noErr)
        var metering: AudioRecordingService.Metering?
        let level = level(after: { metering = service.processAudioLevel(from: buffer) }, of: service)
        XCTAssertEqual(metering, .displayOnly, "multichannel only drives the waveform, not the silence check")
        XCTAssertGreaterThan(level, 0.5)
    }

    func testMonoMicStillCountsForTheSilenceCheck() throws {
        let service = AudioRecordingService()
        let buffer = try sampleBuffer(channels: 1, interleaved: true, amplitude: 0.3)
        var metering: AudioRecordingService.Metering?
        let level = level(after: { metering = service.processAudioLevel(from: buffer) }, of: service)
        XCTAssertEqual(metering, .measured)
        XCTAssertGreaterThan(level, 0.5)
    }

    func testSilenceStaysFlat() throws {
        let service = AudioRecordingService()
        let buffer = try sampleBuffer(channels: 3, interleaved: false, amplitude: 0)
        let level = level(after: { _ = service.processAudioLevel(from: buffer) }, of: service)
        XCTAssertEqual(level, 0)
    }

    func testDecibelMapping() {
        XCTAssertEqual(AudioRecordingService.normalizedLevel(decibels: -160), 0)
        XCTAssertEqual(AudioRecordingService.normalizedLevel(decibels: -25), 0.5, accuracy: 0.001)
        XCTAssertEqual(AudioRecordingService.normalizedLevel(decibels: 3), 1)
        XCTAssertEqual(AudioRecordingService.normalizedLevel(decibels: .nan), 0)
    }
}
