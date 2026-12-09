import Foundation

/// Keeps voice labels stable across diarization passes made during a meeting.
///
/// Each pass clusters everything heard so far from scratch, and its cluster names
/// ("S1", "S2"…) mean nothing from one pass to the next. A name the user gave to
/// "Persona 2" must stay on the same voice, so every pass is matched to the previous
/// one by the time they share: the new cluster that covers most of what "speaker-2"
/// covered before is "speaker-2" now. Clusters that match nothing are new people,
/// numbered on from the highest label so far, in order of first appearance.
///
/// A voice can vanish for a pass — merged into another while there is little of it — and
/// come back. Measured on the meeting bench: five voices, four at minute 6, five again
/// at minute 8, and the returning one took a new number, so a name given to it at
/// minute 3 would have been lost. Voices that disappear are kept as they were last seen,
/// and every pass is matched against each voice's latest evidence — the turns it had in
/// the last pass where it existed — with an optimal assignment, not a greedy one: a
/// merged voice covers the returning one's time too, and greedily it would take its
/// number.
///
/// A voice the user named is never lost to a pass (`label(_:keeping:)`). In a call with
/// many people the passes merge and split voices more often, and a named voice that
/// vanished for one pass came back unnamed, or never came back: the owner lost names
/// given during a meeting (2026-12-09). The user's word outranks the clustering, so a
/// named voice missing from a pass is carved back in where it last spoke.
public struct SpeakerLabeler: Sendable {
    /// The last pass, with stable labels.
    public private(set) var turns: [SpeakerTurn] = []
    /// Every label seen, with its turns in the last pass where it existed.
    private var evidence: [String: [SpeakerTurn]] = [:]
    private var next = 1

    public init() {}

    /// Relabels a pass so it continues the previous one.
    ///
    /// - Parameter kept: labels the user named. One this pass lost (merged into another
    ///   voice, or folded away as a minor one) gets its latest turns back, taken out of
    ///   whichever voice covered them, so its name and its sentences stay where they were.
    public mutating func label(_ pass: [SpeakerTurn], keeping kept: Set<String> = []) -> [SpeakerTurn] {
        let clusters = Self.firstAppearance(pass)
        let labels = evidence.keys.sorted()
        var mapping: [String: String] = [:]
        if !labels.isEmpty, !clusters.isEmpty {
            let size = max(clusters.count, labels.count)
            var shared = [[Double]](repeating: [Double](repeating: 0, count: size), count: size)
            for (c, cluster) in clusters.enumerated() {
                for (l, label) in labels.enumerated() {
                    for a in pass where a.speaker == cluster {
                        for b in evidence[label]! {
                            shared[c][l] += max(0, min(a.end, b.end) - max(a.start, b.start))
                        }
                    }
                }
            }
            let most = shared.flatMap { $0 }.max() ?? 0
            let assignment = Self.optimalAssignment(shared.map { $0.map { most - $0 } })
            for (c, l) in assignment.enumerated() where c < clusters.count && l < labels.count && shared[c][l] > 0 {
                mapping[clusters[c]] = labels[l]
            }
        }
        for cluster in clusters where mapping[cluster] == nil {
            mapping[cluster] = "speaker-\(next)"
            next += 1
        }
        let known = Set(evidence.keys).union(mapping.values)
        next = max(next, (known.compactMap { Int($0.split(separator: "-").last ?? "") }.max() ?? 0) + 1)
        var labelled = pass.map { SpeakerTurn(speaker: mapping[$0.speaker] ?? $0.speaker, start: $0.start, end: $0.end) }
        let present = Set(labelled.map(\.speaker))
        let restored = kept.subtracting(present).sorted().flatMap { evidence[$0] ?? [] }
        if !restored.isEmpty { labelled = Self.overlaying(restored, on: labelled) }
        turns = labelled
        for label in Set(turns.map(\.speaker)) { evidence[label] = turns.filter { $0.speaker == label } }
        return turns
    }

    /// Seconds a voice spoke in the last pass where it existed: what it last weighed,
    /// for a voice missing from the latest pass. Zero for a label never seen.
    public func lastSeconds(of label: String) -> Double {
        (evidence[label] ?? []).reduce(0) { $0 + $1.end - $1.start }
    }

    /// `base` with `overlay`'s turns taking their time: every base turn loses what an
    /// overlay turn covers, and the overlay turns are added. In order of start.
    static func overlaying(_ overlay: [SpeakerTurn], on base: [SpeakerTurn]) -> [SpeakerTurn] {
        let cuts = overlay.sorted { $0.start < $1.start }
        var result: [SpeakerTurn] = []
        for turn in base {
            var pieces = [(turn.start, turn.end)]
            for cut in cuts where cut.end > turn.start && cut.start < turn.end {
                pieces = pieces.flatMap { piece -> [(Double, Double)] in
                    var left: [(Double, Double)] = []
                    if cut.start > piece.0 { left.append((piece.0, min(piece.1, cut.start))) }
                    if cut.end < piece.1 { left.append((max(piece.0, cut.end), piece.1)) }
                    return left.filter { $0.1 > $0.0 }
                }
            }
            result += pieces.map { SpeakerTurn(speaker: turn.speaker, start: $0.0, end: $0.1) }
        }
        return (result + overlay).sorted { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }
    }

    /// The voice speaking most during `start…end`, if any.
    public func speaker(from start: Double, to end: Double) -> String? {
        var seconds: [String: Double] = [:]
        for turn in turns {
            let overlap = max(0, min(end, turn.end) - max(start, turn.start))
            if overlap > 0 { seconds[turn.speaker, default: 0] += overlap }
        }
        return seconds.max { $0.value < $1.value }?.key
    }

    /// Minimum-cost assignment for a square matrix (Hungarian method): row i takes column
    /// result[i].
    static func optimalAssignment(_ cost: [[Double]]) -> [Int] {
        let n = cost.count
        guard n > 0 else { return [] }
        var u = [Double](repeating: 0, count: n + 1), v = [Double](repeating: 0, count: n + 1)
        var p = [Int](repeating: 0, count: n + 1), way = [Int](repeating: 0, count: n + 1)
        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = [Double](repeating: .infinity, count: n + 1)
            var used = [Bool](repeating: false, count: n + 1)
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = Double.infinity, j1 = 0
                for j in 1...n where !used[j] {
                    let current = cost[i0 - 1][j - 1] - u[i0] - v[j]
                    if current < minv[j] { minv[j] = current; way[j] = j0 }
                    if minv[j] < delta { delta = minv[j]; j1 = j }
                }
                for j in 0...n {
                    if used[j] { u[p[j]] += delta; v[j] -= delta } else { minv[j] -= delta }
                }
                j0 = j1
            } while p[j0] != 0
            repeat {
                let j1 = way[j0]
                p[j0] = p[j1]
                j0 = j1
            } while j0 != 0
        }
        var result = [Int](repeating: 0, count: n)
        for j in 1...n where p[j] > 0 { result[p[j] - 1] = j - 1 }
        return result
    }

    private static func firstAppearance(_ turns: [SpeakerTurn]) -> [String] {
        var seen: [String] = []
        for turn in turns.sorted(by: { $0.start < $1.start }) where !seen.contains(turn.speaker) {
            seen.append(turn.speaker)
        }
        return seen
    }
}
