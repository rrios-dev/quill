import Foundation

/// A voice that holds two people, found with nothing marked and nobody known
/// (VOICES.md, 2026-12-11).
///
/// The diarizer clusters on its own voiceprints (pyannote), which put the most alike pair
/// of the bench at chance (VOICES.md S1); WeSpeaker's sentence prints, measured when the
/// meeting ends, tell that pair apart once what every sentence of the voice shares is
/// taken away. So each voice's sentences are split in two on those prints, and the split
/// is kept only when the halves are clearly two voices.
extension VoiceSplit {
    public struct BlindAnalysis: Sendable, Equatable {
        /// `groups[i]` is 0 or 1 for the i-th print.
        public var groups: [Int]
        /// Similarity of the two halves' centres: low means two voices.
        public var between: Float
        /// Each half's mean similarity to its own centre: a person's half is tight, a
        /// half of odd sentences (laughter, crosstalk, noise) is not.
        public var halves: [Float]
    }

    /// Splits prints in two along the direction in which they differ most, once their
    /// common part is removed (the first principal component of the centred prints), then
    /// refines with 2-means on the centred prints. Raw cosine 2-means latches on a lone
    /// odd sentence instead (measured: 17 + 1 on the bench's merged pair, 56 % right; this
    /// gives 94 %).
    public static func blindAnalysis(_ prints: [[Float]]) -> BlindAnalysis {
        let unit = prints.map(normalized)
        guard unit.count >= 2, let width = unit.first?.count, width > 0 else {
            return BlindAnalysis(groups: unit.map { _ in 0 }, between: 1, halves: [1, 1])
        }
        var mean = [Float](repeating: 0, count: width)
        for print in unit { for d in 0..<width { mean[d] += print[d] } }
        mean = mean.map { $0 / Float(unit.count) }
        let centred = unit.map { zip($0, mean).map(-) }

        // Power iteration on the centred prints' scatter, from the farthest print.
        var direction = centred.max { norm($0) < norm($1) }!
        for _ in 0..<60 {
            var next = [Float](repeating: 0, count: width)
            for row in centred {
                let weight = dot(row, direction)
                for d in 0..<width { next[d] += weight * row[d] }
            }
            let length = norm(next)
            guard length > 0 else { break }
            direction = next.map { $0 / length }
        }
        var groups = centred.map { dot($0, direction) > 0 ? 1 : 0 }
        for _ in 0..<20 {
            guard Set(groups).count == 2 else { break }
            let centres = (0..<2).map { group -> [Float] in
                let members = centred.indices.filter { groups[$0] == group }
                var sum = [Float](repeating: 0, count: width)
                for index in members { for d in 0..<width { sum[d] += centred[index][d] } }
                return sum.map { $0 / Float(members.count) }
            }
            let next = centred.map { distance($0, centres[1]) < distance($0, centres[0]) ? 1 : 0 }
            if next == groups { break }
            groups = next
        }
        let centres = centres(unit, groups: groups, only: nil)
        let halves = (0..<2).map { group -> Float in
            let members = unit.indices.filter { groups[$0] == group }
            return members.map { dot(unit[$0], centres[group]) }.reduce(0, +) / Float(max(members.count, 1))
        }
        return BlindAnalysis(groups: groups, between: dot(centres[0], centres[1]), halves: halves)
    }

    static func norm(_ vector: [Float]) -> Float { vector.reduce(0) { $0 + $1 * $1 }.squareRoot() }

    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
    }
}

extension Transcript {
    /// When a voice's sentences are two people. Chosen on the bench and the owner's
    /// meetings (VOICES.md, 2026-12-11): every pair of different people mixed into one
    /// voice from 15 sentences each is found (71 of 71), no voice of one person is split
    /// (0 of 52), and the bench's two most alike women are.
    public struct MergedVoiceRule: Sendable {
        /// Only sentences this long are weighed: shorter ones give noisy prints. The
        /// shorter measured ones then follow the nearer half.
        public var sentenceSeconds: Double
        /// Each half holds at least this many weighed sentences…
        public var minimumSentences: Int
        /// …and this many seconds of speech.
        public var minimumSeconds: Double
        /// Two clearly different voices: both halves at least `clearTightness` tight, and
        /// tighter than they are alike by `clearGap`.
        public var clearTightness: Float
        public var clearGap: Float
        /// Two alike voices: both halves very tight (`alikeTightness`), their centres at
        /// most `alikeBetween` alike — a single person's tight halves stay above 0.88.
        public var alikeTightness: Float
        public var alikeBetween: Float

        public init(sentenceSeconds: Double = 2, minimumSentences: Int = 4, minimumSeconds: Double = 20,
                    clearTightness: Float = 0.65, clearGap: Float = 0.12,
                    alikeTightness: Float = 0.84, alikeBetween: Float = 0.84) {
            self.sentenceSeconds = sentenceSeconds
            self.minimumSentences = minimumSentences
            self.minimumSeconds = minimumSeconds
            self.clearTightness = clearTightness
            self.clearGap = clearGap
            self.alikeTightness = alikeTightness
            self.alikeBetween = alikeBetween
        }

        public static let standard = MergedVoiceRule()

        func holdsTwo(_ analysis: VoiceSplit.BlindAnalysis) -> Bool {
            let tight = analysis.halves.min() ?? 0
            return (tight >= clearTightness && tight - analysis.between >= clearGap)
                || (tight >= alikeTightness && analysis.between <= alikeBetween)
        }
    }

    public struct MergedVoiceSplit: Sendable, Equatable {
        public var from: String
        public var to: String
        /// How many sentences moved to `to`.
        public var moved: Int
    }

    /// Each voice that holds two people becomes two voices: the half with less speech
    /// moves to a new label, with its shorter measured sentences that sound nearer to it.
    /// Sentences not measured stay where they were. `keeping` are voices left whole (the
    /// user said who they are).
    public func splittingMergedVoices(rule: MergedVoiceRule = .standard,
                                      keeping: Set<String> = []) -> (transcript: Transcript, splits: [MergedVoiceSplit]) {
        var result = self
        var splits: [MergedVoiceSplit] = []
        let labels = Set(segments.compactMap { $0.channel == .others ? $0.speaker : nil }).sorted()
        for label in labels where !keeping.contains(label) {
            let measured = segments.indices.filter {
                segments[$0].channel == .others && segments[$0].speaker == label && segments[$0].voiceprint != nil
            }
            let weighed = measured.filter { segments[$0].end - segments[$0].start >= rule.sentenceSeconds }
            guard weighed.count >= 2 * rule.minimumSentences else { continue }
            let analysis = VoiceSplit.blindAnalysis(weighed.map { segments[$0].voiceprint!.values })
            let sides = (0..<2).map { group in weighed.indices.filter { analysis.groups[$0] == group }.map { weighed[$0] } }
            let seconds = sides.map { $0.reduce(0) { $0 + segments[$1].end - segments[$1].start } }
            guard sides.allSatisfy({ $0.count >= rule.minimumSentences }),
                  seconds.allSatisfy({ $0 >= rule.minimumSeconds }),
                  rule.holdsTwo(analysis) else { continue }
            let smaller = seconds[0] < seconds[1] ? 0 : 1
            let centres = VoiceSplit.centres(weighed.map { VoiceSplit.unit(segments[$0].voiceprint!.values) },
                                             groups: analysis.groups, only: nil)
            let short = measured.filter { !weighed.contains($0) }.filter {
                let print = VoiceSplit.unit(segments[$0].voiceprint!.values)
                return VoiceSplit.dot(print, centres[smaller]) > VoiceSplit.dot(print, centres[1 - smaller])
            }
            let moving = sides[smaller] + short
            let newLabel = result.newVoiceLabel
            result.move(moving, to: newLabel)
            splits.append(MergedVoiceSplit(from: label, to: newLabel, moved: moving.count))
        }
        return (result, splits)
    }
}
