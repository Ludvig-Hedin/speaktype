import Foundation

/// Turns microphone loudness into the 0...1 level the recorder waveform draws.
///
/// The waveform used a fixed scale where everything under -50 dB counted as silence. How loud
/// a voice arrives depends on the mic's input volume (other apps change it), the distance and
/// the speaker: real takes had clear speech at -60 to -48 dB, so the pill stood still while it
/// recorded. This meter measures the voice against the room it is in instead.
///
/// Only for display. Silence checks keep the absolute level (`normalizedLevel`).
nonisolated struct VoiceMeter: Sendable {
    /// Room noise must rise this far above the quietest recent sound to count as movement.
    static let gate: Float = 9
    /// Decibels from the gate to a full bar. Keeps small sounds small and normal speech mid-height.
    static let range: Float = 30
    /// Sounds are never measured against a room quieter than this.
    static let lowestFloor: Float = -78
    /// Assumed room until the first pause, so the very first word moves the waveform.
    static let startingFloor: Float = -66

    private var floor = Self.startingFloor

    /// Feed one buffer: its RMS level in dBFS and its length in seconds.
    mutating func level(decibels: Float, seconds: Float) -> Float {
        guard seconds > 0 else { return 0 }
        // Digital silence says nothing about the room; muted and gated mics send it. It is still
        // a pause, so the floor returns to the assumed room instead of creeping up on the voice.
        guard decibels.isFinite, decibels > -100 else {
            floor = min(floor, Self.startingFloor + (floor - Self.startingFloor) * exp(-seconds / 0.25))
            return 0
        }
        let dB = min(0, decibels)
        // Down quickly in a pause, up slowly so a long sentence is not taken for noise.
        let floorTime: Float = dB < floor ? 0.25 : 12
        floor += (dB - floor) * (1 - exp(-seconds / floorTime))
        floor = max(floor, Self.lowestFloor)
        return max(0, min(1, (dB - floor - Self.gate) / Self.range))
    }
}
