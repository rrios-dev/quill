import Foundation
import Testing

@testable import Quill

/// Which voices the live panel keeps when a diarization pass loses them
/// (`MeetingsCoordinator.keepsVoice`): in a call with many people the owner lost voices
/// already named (2026-12-09).
@Suite("Live voices")
struct LiveVoicesTests {
    private func voice(name: String = "", personID: UUID? = nil, rejected: [UUID] = []) -> MeetingsCoordinator.LiveVoice {
        var voice = MeetingsCoordinator.LiveVoice(label: "speaker-3", name: name, roleID: nil, seconds: 4)
        voice.personID = personID
        voice.rejected = rejected
        return voice
    }

    @Test("a named voice stays however little it spoke")
    func namedStays() {
        #expect(MeetingsCoordinator.keepsVoice(voice(name: "Fran"), lastSeconds: 2))
        #expect(MeetingsCoordinator.keepsVoice(voice(personID: UUID()), lastSeconds: 0))
        #expect(MeetingsCoordinator.keepsVoice(voice(rejected: [UUID()]), lastSeconds: 3))
    }

    @Test("an unnamed voice stays once it spoke for a while")
    func substantialStays() {
        #expect(MeetingsCoordinator.keepsVoice(voice(), lastSeconds: 40))
    }

    @Test("a short unnamed voice, likely two people at once, goes")
    func ghostGoes() {
        #expect(!MeetingsCoordinator.keepsVoice(voice(), lastSeconds: 6))
    }
}
