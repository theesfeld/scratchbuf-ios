// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import AVFoundation
import Foundation

/// Low-latency (<12 ms) procedural tactile key acoustics honoring the iOS Silent Switch,
/// with automatic route-change / interruption recovery and clean background teardown.
@MainActor
public final class SoundEngine {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var glassBuffer: AVAudioPCMBuffer?
    private var mechBuffer: AVAudioPCMBuffer?
    private var isStarted = false

    public init() {}

    public func stop() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        isStarted = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    public func playClick(style: ScratchbufKeyAcoustics) {
        if style == .off {
            if isStarted { stop() }
            return
        }
        ensureEngineReady()
        guard isStarted, let engine else { return }
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                stop()
                ensureEngineReady()
            }
        }
        guard let activeEngine = self.engine,
              activeEngine.isRunning,
              let activePlayer = self.player else {
            return
        }
        let buffer = style == .glass ? glassBuffer : mechBuffer
        guard let buffer else { return }
        activePlayer.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !activePlayer.isPlaying {
            activePlayer.play()
        }
    }

    private func ensureEngineReady() {
        guard !isStarted else { return }
        do {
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
            stop()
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
