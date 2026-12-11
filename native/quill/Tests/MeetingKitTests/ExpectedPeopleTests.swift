import Foundation
import ListenKit
import Testing
import SynthesisKit
@testable import MeetingKit

/// The people the user lists before or during a meeting (`ExpectedPeople`, J-30).
struct ExpectedPeopleTests {
    private func person(_ name: String, roleID: String? = nil, voice axis: Int? = nil) -> Person {
        var person = Person(name: name, roleID: roleID)
        if let axis { person.voices = [VoiceSample(meetingID: UUID(), voiceprint: VoiceRecognitionTests.print(axis))] }
        return person
    }

    @Test func aKnownNameLinksTheDirectoryPersonWithTheirRole() throws {
        let fran = person("Fran", roleID: "po", voice: 0)
        let resolved = try #require(ExpectedPeople.resolve(name: "  fran ", roleID: nil, in: [fran]))
        #expect(resolved.personID == fran.id)
        #expect(resolved.name == "Fran")
        #expect(resolved.roleID == "po")
    }

    @Test func aSharedOrUnknownNameStaysUnlinked() {
        let directory = [person("Lucía"), person("Lucía")]
        #expect(ExpectedPeople.resolve(name: "Lucía", roleID: "dev", in: directory)?.personID == nil)
        #expect(ExpectedPeople.resolve(name: "Marta", roleID: nil, in: directory)?.personID == nil)
        #expect(ExpectedPeople.resolve(name: "   ", roleID: nil, in: directory) == nil)
    }

    @Test func theSamePersonIsListedOnce() {
        let list = ExpectedPeople.adding(ExpectedPerson(name: "Hugo"), to: [])
        #expect(ExpectedPeople.adding(ExpectedPerson(name: "hugo"), to: list).count == 1)
        #expect(ExpectedPeople.adding(ExpectedPerson(name: "Ana"), to: list).count == 2)
    }

    @Test func unassignedPutsThoseWithoutAVoiceFirstAndLeavesOutTheNamed() {
        let fran = person("Fran", voice: 0)
        let list = [ExpectedPerson(name: "Fran", personID: fran.id), ExpectedPerson(name: "Ana"),
                    ExpectedPerson(name: "Hugo")]
        let open = ExpectedPeople.unassigned(list, names: ["speaker-2": "hugo"], people: [:], directory: [fran])
        #expect(open.map(\.name) == ["Ana", "Fran"])
        let none = ExpectedPeople.unassigned(list, names: [:], people: ["speaker-1": fran.id], directory: [fran])
        #expect(none.map(\.name) == ["Ana", "Hugo"])
    }

    @Test func anExpectedPersonIsProposedOnAFainterLikeness() {
        let fran = person("Fran", voice: 0)
        // 0.55 alike: under the usual threshold, over the one for people the user expects.
        let voice = Voiceprint([0.55, 0.835, 0, 0, 0, 0, 0, 0])
        let plain = VoiceRecognition.suggestions(voices: ["speaker-1": voice], people: [fran], named: [:])
        #expect(plain.isEmpty)
        let expected = VoiceRecognition.suggestions(voices: ["speaker-1": voice], people: [fran], named: [:],
                                                    expected: [fran.id])
        #expect(expected["speaker-1"]?.personID == fran.id)
    }

    @Test func aRecordWithoutExpectedPeopleStillReads() throws {
        let record = VoiceRecognitionTests.meeting(["speaker-1": 0])
        var data = try JSONEncoder().encode(record)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["expected"] = nil
        data = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(MeetingRecord.self, from: data).expected == nil)
    }
}

@Suite("Listed people with their role")
struct ExpectedRoleTests {
    @Test("an entry may carry its role in a trailing parenthesis")
    func parsing() {
        #expect(ExpectedPeople.parse("Lucy (Tech Lead)") == ("Lucy", "Tech Lead"))
        #expect(ExpectedPeople.parse("  Andrew  ") == ("Andrew", nil))
        #expect(ExpectedPeople.parse("Mary Ann (client) ") == ("Mary Ann", "client"))
        // Empty parentheses carry no role; a parenthesis alone is a name.
        #expect(ExpectedPeople.parse("Peter ()") == ("Peter", nil))
        #expect(ExpectedPeople.parse("(Tech Lead)") == ("(Tech Lead)", nil))
    }

    @Test("a role is found by id or by name, ignoring case and accents")
    func lookup() {
        let roles = [MeetingRole(id: "tech-lead", name: "Tech Lead", summary: ""),
                     MeetingRole(id: "support", name: "Sóporte", summary: "")]
        #expect(ExpectedPeople.role("tech lead", in: roles)?.id == "tech-lead")
        #expect(ExpectedPeople.role("TECH-LEAD", in: roles)?.id == "tech-lead")
        #expect(ExpectedPeople.role("soporte", in: roles)?.id == "support")
        #expect(ExpectedPeople.role("Designer", in: roles) == nil)
    }
}
