import Foundation
import MeetingKit
import Testing

@testable import Quill

/// Which lines an agent following a call gets (`MeetingsCoordinator.agentRange`): with
/// `since` it must miss none and get none twice, however late it asks (J-31).
@Suite("Following a call live")
struct LiveFollowTests {
    @Test("without since, the last lines")
    func last() {
        #expect(MeetingsCoordinator.agentRange(total: 50, last: 20, since: nil) == 30..<50)
        #expect(MeetingsCoordinator.agentRange(total: 5, last: 20, since: nil) == 0..<5)
        #expect(MeetingsCoordinator.agentRange(total: 5, last: 0, since: nil) == 5..<5)
    }

    @Test("with since, every line from it on, chained by next_since")
    func chained() {
        let first = MeetingsCoordinator.agentRange(total: 12, last: 20, since: 0)
        #expect(first == 0..<12)
        // Three more lines arrive; the next call starts where the last one ended.
        #expect(MeetingsCoordinator.agentRange(total: 15, last: 20, since: first.upperBound) == 12..<15)
        // Nothing new: an empty range that keeps the same next_since.
        #expect(MeetingsCoordinator.agentRange(total: 15, last: 20, since: 15) == 15..<15)
    }

    @Test("a long meeting comes in pages; a since past the end gives nothing")
    func pages() {
        let limit = MeetingsCoordinator.agentLinesPerCall
        #expect(MeetingsCoordinator.agentRange(total: 1_000, last: 20, since: 0) == 0..<limit)
        #expect(MeetingsCoordinator.agentRange(total: 1_000, last: 20, since: limit) == limit..<(2 * limit))
        #expect(MeetingsCoordinator.agentRange(total: 10, last: 20, since: 99) == 10..<10)
        #expect(MeetingsCoordinator.agentRange(total: 10, last: 20, since: -3) == 0..<10)
    }
}

/// The live panel's single row of people (J-32): listed people and heard voices as one list.
@Suite("People in the live panel")
struct LivePeopleTests {
    typealias Voice = MeetingsCoordinator.LiveVoice

    @Test("a listed person takes the voice named as them; the rest of the voices follow")
    func merged() {
        let lucy = ExpectedPerson(name: "Lucy", roleID: "tech-lead")
        let peter = ExpectedPerson(name: "Peter", roleID: "client")
        let voices = [Voice(label: "speaker-1", name: "", seconds: 10),
                      Voice(label: "speaker-2", name: "lucy", roleID: nil, seconds: 20)]
        let people = MeetingsCoordinator.people(expected: [lucy, peter], voices: voices)
        #expect(people.map { $0.expected?.name } == ["Lucy", "Peter", nil])
        #expect(people.map { $0.voice?.label } == ["speaker-2", nil, "speaker-1"])
        // The voice has no role of its own: the one given when listing shows.
        #expect(people[0].roleID == "tech-lead")
        #expect(people[1].roleID == "client")
    }

    @Test("a voice tied to a directory person is theirs even under another spelling")
    func byDirectory() {
        let id = UUID()
        let anne = ExpectedPerson(name: "Anne", personID: id)
        var voice = Voice(label: "speaker-3", name: "Ana", roleID: "support", seconds: 5)
        voice.personID = id
        let people = MeetingsCoordinator.people(expected: [anne], voices: [voice])
        #expect(people.count == 1)
        #expect(people[0].voice?.label == "speaker-3")
        #expect(people[0].roleID == "support")
    }

    @Test("one voice is never two people")
    func oneVoiceOnce() {
        let people = MeetingsCoordinator.people(
            expected: [ExpectedPerson(name: "Sam"), ExpectedPerson(name: "sam")],
            voices: [Voice(label: "speaker-1", name: "Sam", seconds: 5)])
        #expect(people.compactMap { $0.voice?.label } == ["speaker-1"])
    }
}
