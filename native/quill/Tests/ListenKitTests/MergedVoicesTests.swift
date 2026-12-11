import Testing

@testable import ListenKit

/// A voice that holds two people, found with nothing marked: prints made of a part every
/// sentence shares, a small part of each person's own and some noise, like two alike
/// voices measured sentence by sentence.
@Suite("Merged voices")
struct MergedVoicesTests {
    /// Deterministic noise.
    struct Noise {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int(state >> 40) % 2001 - 1000) / 1000
        }
    }

    /// `person` 0 or 1 leans 0.3 towards its own direction; 2 is a third, distinct voice.
    static func print(_ person: Int, noise: inout Noise, spread: Float = 0.06) -> [Float] {
        var values: [Float] = [1, 1, 1, 1, 0, 0, 0, 0, 0, 0]
        switch person {
        case 0: values[4] += 0.3
        case 1: values[5] += 0.3
        default: values = [0, 0, 0, 0, 0, 0, 1, 1, 1, 1]
        }
        return values.map { $0 + spread * noise.next() }
    }

    static func segment(_ start: Double, seconds: Double, speaker: String, print: [Float]) -> TranscriptSegment {
        TranscriptSegment(channel: .others, start: start, end: start + seconds, text: "…", speaker: speaker,
                          voiceprint: Voiceprint(print))
    }

    @Test("two alike people come apart along what differs once what they share is removed")
    func blind() {
        var noise = Noise(state: 7)
        let people = [0, 1, 0, 0, 1, 1, 0, 1, 0, 1, 1, 0]
        let analysis = VoiceSplit.blindAnalysis(people.map { Self.print($0, noise: &noise) })
        #expect(zip(analysis.groups, people).allSatisfy { $0 == $1 } || zip(analysis.groups, people).allSatisfy { $0 != $1 })
        #expect(analysis.between > 0.9, "alike voices: their centres are close")
        #expect(analysis.halves.allSatisfy { $0 > analysis.between })
    }

    @Test("a voice holding two people is split; the half with less speech moves, with its short sentences")
    func split() {
        var noise = Noise(state: 11)
        var segments: [TranscriptSegment] = []
        var time = 0.0
        for person in [0, 1, 0, 0, 1, 0, 1, 0, 1, 0] {
            segments.append(Self.segment(time, seconds: person == 0 ? 6 : 5, speaker: "speaker-1", print: Self.print(person, noise: &noise)))
            time += 7
        }
        segments.append(Self.segment(time, seconds: 1.5, speaker: "speaker-1", print: Self.print(1, noise: &noise)))
        segments.append(Self.segment(time + 2, seconds: 1, speaker: "speaker-1", print: Self.print(0, noise: &noise)))
        for _ in 0..<6 {
            time += 7
            segments.append(Self.segment(time, seconds: 5, speaker: "speaker-2", print: Self.print(2, noise: &noise)))
        }
        let transcript = Transcript(startedAt: .now, locale: "es_ES", source: "test", segments: segments)
        let result = transcript.splittingMergedVoices(rule: .init(alikeTightness: 0.99, alikeBetween: 0.98))

        let weighed = segments.filter { $0.speaker == "speaker-1" && $0.end - $0.start >= 2 }
        let analysis = VoiceSplit.blindAnalysis(weighed.map { $0.voiceprint!.values })
        #expect(result.splits == [Transcript.MergedVoiceSplit(from: "speaker-1", to: "speaker-3", moved: 5)], "\(analysis)")
        let moved = result.transcript.segments.indices.filter { result.transcript.segments[$0].speaker == "speaker-3" }
        #expect(moved == [1, 4, 6, 8, 10], "person 1's four sentences and their short one")
        #expect(result.transcript.segments.filter { $0.speaker == "speaker-2" }.count == 6, "a voice of one person stays whole")
    }

    @Test("one person's voice is not split, nor is a voice the user asked to keep")
    func kept() {
        var noise = Noise(state: 3)
        let one = (0..<12).map { Self.segment(Double($0) * 6, seconds: 5, speaker: "speaker-1", print: Self.print(0, noise: &noise, spread: 0.15)) }
        #expect(Transcript(startedAt: .now, locale: "es_ES", source: "test", segments: one).splittingMergedVoices().splits.isEmpty)

        let two = (0..<12).map { Self.segment(Double($0) * 6, seconds: 5, speaker: "speaker-1", print: Self.print($0 % 2 == 0 ? 0 : 2, noise: &noise)) }
        let transcript = Transcript(startedAt: .now, locale: "es_ES", source: "test", segments: two)
        #expect(transcript.splittingMergedVoices().splits.count == 1, "two clearly different people")
        #expect(transcript.splittingMergedVoices(keeping: ["speaker-1"]).splits.isEmpty)
    }

    @Test("too little speech on either side is no split")
    func tooLittle() {
        var noise = Noise(state: 5)
        let segments = (0..<6).map { Self.segment(Double($0) * 6, seconds: 5, speaker: "speaker-1", print: Self.print($0 % 2 == 0 ? 0 : 2, noise: &noise)) }
        #expect(Transcript(startedAt: .now, locale: "es_ES", source: "test", segments: segments).splittingMergedVoices().splits.isEmpty)
    }
}
