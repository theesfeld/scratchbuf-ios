// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import AVFoundation
import Foundation

/// Low-latency (<12 ms) procedural tactile key acoustics honoring the iOS Silent Switch.
@MainActor
public final class SoundEngine {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var glassBuffer: AVAudioPCMBuffer?
    private var mechBuffer: AVAudioPCMBuffer?
    private var isStarted = false

    public init() {}

    public func playClick(style: ScratchbufKeyAcoustics) {
        guard style != .off else { return }
        ensureEngineReady()
        guard isStarted, let engine, let player else { return }
        if !engine.isRunning {
            try? engine.start()
        }
        guard engine.isRunning else { return }
        let buffer = style == .glass ? glassBuffer : mechBuffer
        guard let buffer else { return }
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !player.isPlaying {
            player.play()
        }
    }

    private func ensureEngineReady() {
        guard !isStarted else { return }
        do {
            // `.ambient` mixes with background audio and honors Silent Switch automatically.
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient, mode: .default)
            try session.setActive(true)

            let audioEngine = AVAudioEngine()
            let node = AVAudioPlayerNode()
            audioEngine.attach(node)

            let sampleRate: Double = 44_100
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                return
            }
            audioEngine.connect(node, to: audioEngine.mainMixerNode, format: format)

            glassBuffer = synthesizeClick(format: format, freqHz: 1_950, decayMs: 7.5, gain: 0.14)
            mechBuffer = synthesizeClick(format: format, freqHz: 780, decayMs: 11.0, gain: 0.20)

            try audioEngine.start()
            self.engine = audioEngine
            self.player = node
            self.isStarted = true
        } catch {
            isStarted = false
        }
    }

    private func synthesizeClick(
        format: AVAudioFormat,
        freqHz: Double,
        decayMs: Double,
        gain: Float
    ) -> AVAudioPCMBuffer? {
        let frameCount = AVAudioFrameCount((format.sampleRate * decayMs / 1_000.0).rounded())
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channel = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = frameCount
        let sr = format.sampleRate
        for i in 0..<Int(frameCount) {
            let t = Double(i) / sr
            let env = exp(-t * 1_000.0 / (decayMs * 0.28))
            let tone = sin(2.0 * .pi * freqHz * t) * 0.72 + sin(2.0 * .pi * freqHz * 2.1 * t) * 0.28
            channel[i] = Float(tone * env) * gain
        }
        return buffer
    }
}
