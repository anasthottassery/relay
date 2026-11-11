//
//  RelayTests.swift
//  RelayTests
//
//  Created by Anas on 11/08/26.
//

import AVFoundation
import Testing
@testable import Relay

struct RelayTests {

    @Test(arguments: [true, false])
    func captureCopiesFirstAndChangingCallbackSizes(interleaved: Bool) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000, channels: 2, interleaved: interleaved))
        let slot = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        for frames: AVAudioFrameCount in [512, 128, 1024, 4096, 1] {
            let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            input.frameLength = frames
            let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input.audioBufferList))
            for (channel, buffer) in source.enumerated() {
                let samples = try #require(buffer.mData).assumingMemoryBound(to: Float.self)
                for index in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.size {
                    samples[index] = Float(channel * 10_000 + index)
                }
            }
            #expect(RelayCaptureBufferCopier.copy(input.audioBufferList, to: slot) == .copied)
            #expect(slot.frameLength == frames)
            let copied = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: slot.audioBufferList))
            for (channel, buffer) in copied.enumerated() {
                let samples = try #require(buffer.mData).assumingMemoryBound(to: Float.self)
                for index in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.size {
                    #expect(samples[index] == Float(channel * 10_000 + index))
                }
            }
        }
    }

    @Test func captureRejectsInvalidInputAndSkipsEmptyCallbacks() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000, channels: 2, interleaved: true))
        let slot = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32))
        #expect(RelayCaptureBufferCopier.copy(input.audioBufferList, to: slot) == .empty)
        input.frameLength = 32
        #expect(RelayCaptureBufferCopier.copy(input.audioBufferList, to: slot) == .tooLarge)
        input.frameLength = 8
        var list = input.audioBufferList.pointee
        list.mBuffers.mDataByteSize = 7 // Not a whole stereo Float32 frame.
        #expect(RelayCaptureBufferCopier.copy(&list, to: slot) == .formatMismatch)
        list = input.audioBufferList.pointee
        list.mBuffers.mData = nil
        #expect(RelayCaptureBufferCopier.copy(&list, to: slot) == .formatMismatch)
        list = input.audioBufferList.pointee
        list.mBuffers.mNumberChannels = 1
        #expect(RelayCaptureBufferCopier.copy(&list, to: slot) == .formatMismatch)
        #expect(RelayCaptureBufferCopier.copy(input.audioBufferList, to: slot) == .copied)
    }

    @Test func captureRejectsDifferentBufferLayout() throws {
        let interleaved = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000, channels: 2, interleaved: true))
        let planar = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000, channels: 2, interleaved: false))
        let slot = try #require(AVAudioPCMBuffer(pcmFormat: interleaved, frameCapacity: 16))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: planar, frameCapacity: 8))
        input.frameLength = 8
        #expect(RelayCaptureBufferCopier.copy(input.audioBufferList, to: slot) == .formatMismatch)
    }

}
