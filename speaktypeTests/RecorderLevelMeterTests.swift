import AVFoundation
import os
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

    /// Real takes from the built-in mic at a low input volume: speech at -60 to -50 dB over a
    /// -80 dB room. The fixed scale called all of it silence, so the pill stood still.
    func testQuietVoiceMovesTheWaveform() throws {
        let service = AudioRecordingService()
        let room = try sampleBuffer(channels: 3, interleaved: false, amplitude: 0.00014)  // -80 dB
        let voice = try sampleBuffer(channels: 3, interleaved: false, amplitude: 0.0028)  // -54 dB
        let firstWord = level(after: { _ = service.processAudioLevel(from: voice) }, of: service)
        XCTAssertGreaterThan(firstWord, 0.05, "the first word moves it, before any pause")
        let quiet = level(after: { for _ in 0..<50 { _ = service.processAudioLevel(from: room) } }, of: service)
        XCTAssertEqual(quiet, 0, "a quiet room stays still")
        let spoken = level(after: { _ = service.processAudioLevel(from: voice) }, of: service)
        XCTAssertGreaterThan(spoken, 0.3)
    }

    /// The silence check keeps the fixed scale; only the drawing changed.
    func testQuietSoundStillCountsAsSilenceForTheCheck() async throws {
        let service = AudioRecordingService()
        let voice = try sampleBuffer(channels: 1, interleaved: true, amplitude: 0.0028)
        _ = service.processAudioLevel(from: voice)
        let peak = await service.lastRecordingPeakLevel()
        XCTAssertEqual(peak, 0)
    }

    func testVoiceMeterKeepsMovingAndIgnoresRoomNoise() {
        let frame: Float = 0.021
        var meter = VoiceMeter()
        // Room hiss wobbling a few dB stays still once the meter knows the room.
        for i in 0..<200 { _ = meter.level(decibels: -62 + 3 * sin(Float(i)), seconds: frame) }
        for i in 0..<200 {
            XCTAssertEqual(meter.level(decibels: -62 + 3 * sin(Float(i)), seconds: frame), 0)
        }
        // Ten seconds of talking with short gaps between words never fades out.
        var last: Float = 0
        for i in 0..<480 {
            let gap = i % 24 >= 20
            let level = meter.level(decibels: gap ? -62 : -45, seconds: frame)
            if !gap { last = level }
        }
        XCTAssertGreaterThan(last, 0.15)
        XCTAssertEqual(meter.level(decibels: -160, seconds: frame), 0, "digital silence")
        XCTAssertEqual(meter.level(decibels: .nan, seconds: frame), 0)
        XCTAssertLessThanOrEqual(meter.level(decibels: 6, seconds: frame), 1)
    }

    /// Noise-suppressing mics send exact zeros between words.
    func testGatedMicKeepsMoving() {
        var meter = VoiceMeter()
        var last: Float = 0
        for i in 0..<1500 {
            let gap = i % 24 >= 18
            let level = meter.level(decibels: gap ? -160 : -54, seconds: 0.021)
            if !gap { last = level }
        }
        XCTAssertGreaterThan(last, 0.05)
    }

    /// The level stays at exactly zero after the last word; the bars must still come to rest.
    @MainActor
    func testBarsSinkToRestWhenTheLevelStaysAtZero() {
        let smoother = LevelSmoother()
        var time = 0.0
        var height: CGFloat = 0
        for _ in 0..<15 { time += 1.0 / 30; height = smoother.follow(0.5, at: time) }
        XCTAssertGreaterThan(height, 0.5)
        for _ in 0..<30 { time += 1.0 / 30; height = smoother.follow(0, at: time) }
        XCTAssertLessThan(height, 0.01)
    }

    /// Meetings share the meter: a quiet voice moves the pill, silence does not.
    func testMeetingTrackFollowsAQuietVoice() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let track = try MeetingTrack(
            url: folder.appendingPathComponent("mic.caf"), input: format.streamDescription.pointee, origin: 0)
        defer { track.close() }
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        pcm.frameLength = 1024
        func feed(_ amplitude: Float) -> Float {
            for i in 0..<1024 { pcm.floatChannelData![0][i] = amplitude * sin(Float(i) * 0.3) }
            track.append(1024, pcm.audioBufferList, hostTime: 0)
            return track.level.withLock { $0 }
        }
        XCTAssertEqual(feed(0), 0)
        for _ in 0..<50 { _ = feed(0.00014) }
        XCTAssertLessThan(feed(0.00014), 0.01)
        XCTAssertGreaterThan(feed(0.0028), 0.3)
    }

    func testDecibelMapping() {
        XCTAssertEqual(AudioRecordingService.normalizedLevel(decibels: -160), 0)
        XCTAssertEqual(AudioRecordingService.normalizedLevel(decibels: -25), 0.5, accuracy: 0.001)
        XCTAssertEqual(AudioRecordingService.normalizedLevel(decibels: 3), 1)
        XCTAssertEqual(AudioRecordingService.normalizedLevel(decibels: .nan), 0)
    }
}
