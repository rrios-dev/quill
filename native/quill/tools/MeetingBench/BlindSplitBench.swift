import Foundation
import ListenKit
import MeetingKit
import SpeakerKit

/// Does a voice that holds two people show it in its sentences' WeSpeaker prints, with
/// nothing marked and nobody known (VOICES.md, 2026-12-11)? Per voice: who is really in
/// it, and how far apart the two halves of a blind split are.
enum BlindSplitBench {
    /// The case through the product's pipeline with each sentence measured, kept beside
    /// the case so the analysis can be run again without transcribing.
    static func measured(case name: String, cache: URL, models: URL) async throws -> Transcript {
        let directory = cache.appendingPathComponent("cases/\(name)")
        let file = directory.appendingPathComponent("reports/measured.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        if ProcessInfo.processInfo.environment["BENCH_REMEASURE"] == nil,
           let data = try? Data(contentsOf: file), let transcript = try? decoder.decode(Transcript.self, from: data) {
            return transcript
        }
        let (_, transcript, _) = try await Pipeline.run(caseDirectory: directory, models: models)
        let embedder = SpeakerEmbedder(modelsDirectory: models.appendingPathComponent("streaming"))
        try await embedder.prepare()
        let measured = embedder.measuringSegments(of: transcript, samples: try Audio.load(directory.appendingPathComponent("others.wav")))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(measured).write(to: file)
        return measured
    }

    static func run(cases: [String], cache: URL, models: URL) async throws {
        for name in cases {
            let directory = cache.appendingPathComponent("cases/\(name)")
            let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: directory.appendingPathComponent("reference.json")))
            let transcript = try await measured(case: name, cache: cache, models: models)
            print("▸ \(name)")
            report(transcript) { KnownVoicesBench.truth($0, in: reference) }
            let split = transcript.splittingMergedVoices()
            let before = purity(transcript) { KnownVoicesBench.truth($0, in: reference) }
            let after = purity(split.transcript) { KnownVoicesBench.truth($0, in: reference) }
            print("  product rule: \(split.splits.isEmpty ? "no split" : split.splits.map { "\($0.from)→\($0.to) \($0.moved)" }.joined(separator: ", "))"
                  + String(format: "; sentences with their voice's main person %.1f %% → %.1f %%", before * 100, after * 100))
        }
    }

    /// The owner's meetings: no reference, so the halves are read against the names given.
    static func real(dataDirectory: URL) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let files = try FileManager.default.contentsOfDirectory(at: dataDirectory.appendingPathComponent("meetings"),
                                                                includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        for file in files.sorted(by: { $0.path < $1.path }) {
            guard let meeting = try? decoder.decode(MeetingRecord.self, from: Data(contentsOf: file)),
                  meeting.transcript.segments.contains(where: { $0.voiceprint != nil }) else { continue }
            print("▸ \(file.lastPathComponent.prefix(8)) \(Int(meeting.duration / 60)) min")
            report(meeting.transcript) { _ in nil }
            let split = meeting.transcript.splittingMergedVoices()
            if !split.splits.isEmpty {
                print("  product rule: " + split.splits.map { "\($0.from)→\($0.to) \($0.moved)" }.joined(separator: ", "))
            }
        }
    }

    /// Share of measured sentences whose voice's most common true person is theirs.
    static func purity(_ transcript: Transcript, truth: (TranscriptSegment) -> String?) -> Double {
        var byVoice: [String: [String: Int]] = [:]
        for segment in transcript.segments where segment.channel == .others && segment.voiceprint != nil {
            guard let label = segment.speaker, let who = truth(segment) else { continue }
            byVoice[label, default: [:]][who, default: 0] += 1
        }
        let total = byVoice.values.flatMap(\.values).reduce(0, +)
        let main = byVoice.values.map { $0.values.max() ?? 0 }.reduce(0, +)
        return total == 0 ? 0 : Double(main) / Double(total)
    }

    static func report(_ transcript: Transcript, truth: (TranscriptSegment) -> String?) {
        let labels = Set(transcript.segments.compactMap { $0.channel == .others ? $0.speaker : nil }).sorted()
        for label in labels {
            let mine = transcript.segments.filter { $0.speaker == label && $0.voiceprint != nil }
            guard mine.count >= 4 else { continue }
            var counts: [String: Int] = [:]
            for segment in mine { if let who = truth(segment) { counts[who, default: 0] += 1 } }
            let named = transcript.names[label].map { " \($0)" } ?? ""
            let composition = counts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            let analysis = VoiceSplit.blindAnalysis(mine.map { $0.voiceprint!.values })
            var line = "  \(label)\(named): \(mine.count) sentences"
            if !composition.isEmpty { line += " [\(composition)]" }
            line += String(format: " · halves %d/%d tight %.2f/%.2f apart %.2f",
                           analysis.groups.filter { $0 == 0 }.count, analysis.groups.filter { $0 == 1 }.count,
                           analysis.halves[0], analysis.halves[1], analysis.between)
            if counts.count >= 2 {
                // How well the halves follow the true people: best of the two pairings.
                let people = counts.sorted { $0.value > $1.value }.map(\.key)
                let hits = zip(mine, analysis.groups).filter { segment, group in
                    let who = truth(segment)
                    return (who == people[0] && group == 0) || (who == people[1] && group == 1)
                }.count
                let flipped = zip(mine, analysis.groups).filter { segment, group in
                    let who = truth(segment)
                    return (who == people[0] && group == 1) || (who == people[1] && group == 0)
                }.count
                line += String(format: " · halves follow people %.0f %%", Double(max(hits, flipped)) / Double(mine.count) * 100)
                let unit = mine.map { VoiceSplit.unit($0.voiceprint!.values) }
                let who = mine.map(truth)
                func mean(_ pairs: [(Int, Int)]) -> Float {
                    pairs.isEmpty ? .nan : pairs.map { zip(unit[$0.0], unit[$0.1]).reduce(0) { $0 + $1.0 * $1.1 } }.reduce(0, +) / Float(pairs.count)
                }
                let pairs = unit.indices.flatMap { i in unit.indices.filter { $0 > i }.map { (i, $0) } }
                let a = pairs.filter { who[$0.0] == people[0] && who[$0.1] == people[0] }
                let b = pairs.filter { who[$0.0] == people[1] && who[$0.1] == people[1] }
                let across = pairs.filter { Set([who[$0.0], who[$0.1]]) == Set([people[0], people[1]]) }
                line += String(format: "\n      within %.2f / %.2f, across %.2f", mean(a), mean(b), mean(across))
                if ProcessInfo.processInfo.environment["BENCH_DUMP"] != nil {
                    for (i, segment) in mine.enumerated() {
                        let row = unit.indices.map { String(format: "%.2f", zip(unit[i], unit[$0]).reduce(0) { $0 + $1.0 * $1.1 }) }
                        print(String(format: "      %@ %5.1f s %@", (who[i] ?? "?").padding(toLength: 10, withPad: " ", startingAt: 0), segment.end - segment.start, row.joined(separator: " ")))
                    }
                }
            }
            print(line)
        }
    }
}
