import AVFoundation
import Foundation
@testable import MusicCore
import XCTest

final class EqualizerResponseTests: XCTestCase {
    func testHarmanPresetUsesCombinedResponseHeadroom() throws {
        let preset = try XCTUnwrap(EQPreset.builtIn.first { $0.id == "harman-style" })
        var settings = EQSettings()
        settings.enabled = true
        settings.gains = preset.gains
        XCTAssertEqual(settings.maximumBoost, 3.06, accuracy: 0.2)
        XCTAssertEqual(settings.effectivePreamp, -3.56, accuracy: 0.2)
        XCTAssertGreaterThan(settings.effectivePreamp, -5, "Headroom must not sum overlapping bands.")

        let bass = try response(settings, frequency: 63)
        let mid = try response(settings, frequency: 1_000)
        XCTAssertEqual(bass - mid, 2.3, accuracy: 0.5)
        XCTAssertLessThanOrEqual(bass, -0.3, "The boosted band must stay below full scale.")
    }

    func testFlatAndDisabledSettingsBypassFilters() {
        var settings = EQSettings()
        XCTAssertTrue(settings.isTransparent)
        settings.enabled = true
        XCTAssertTrue(settings.isTransparent, "Zero gains should bypass the filters.")
        settings.gains = EQPreset.builtIn.first { $0.id == "harman-style" }!.gains
        XCTAssertFalse(settings.isTransparent)
    }

    private func response(_ settings: EQSettings, frequency: Float) throws -> Double {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let engine = AVAudioEngine(), source = AVAudioPlayerNode()
        let eq = AVAudioUnitEQ(numberOfBands: 10)
        engine.attach(source); engine.attach(eq)
        engine.connect(source, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
        EqualizerDSP.configure(eq, settings: settings)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        let frames = 48_000
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        input.frameLength = AVAudioFrameCount(frames)
        let omega = 2 * Double.pi * Double(frequency) / 48_000
        for channel in 0..<2 {
            for frame in 0..<frames {
                input.floatChannelData![channel][frame] = 0.1 * Float(sin(omega * Double(frame)))
            }
        }
        source.scheduleBuffer(input)
        try engine.start(); source.play()
        defer { source.stop(); engine.stop() }
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        var sum = 0.0, count = 0
        for block in 0..<12 {
            let status = try engine.renderOffline(4096, to: output)
            XCTAssertEqual(status, .success)
            guard block > 3 else { continue }
            for frame in 0..<Int(output.frameLength) {
                let sample = Double(output.floatChannelData![0][frame])
                sum += sample * sample; count += 1
            }
        }
        let rms = sqrt(sum / Double(max(1, count)))
        return 20 * log10(max(rms, 1e-12) / (0.1 / sqrt(2)))
    }
}
