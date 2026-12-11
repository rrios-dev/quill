import Foundation
import SynthesisKit

/// Someone the user said will be in a meeting, before or while it is recorded.
///
/// In a call the user usually knows who is coming. Saying it first narrows every
/// voice to a few names: a voice Quill knows from an earlier meeting is proposed with
/// less certainty than for a stranger (`VoiceRecognition.expectedThreshold`), and a
/// voice nobody recognises is asked about with the expected people Quill has no voice
/// of yet ("who is this?"). Owner's request, 2026-12-09 (JOURNAL J-30).
public struct ExpectedPerson: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var roleID: String?
    /// The directory's person, when the name is somebody Quill has met.
    public var personID: UUID?

    public init(id: UUID = UUID(), name: String, roleID: String? = nil, personID: UUID? = nil) {
        self.id = id
        self.name = name
        self.roleID = roleID
        self.personID = personID
    }
}

public enum ExpectedPeople {
    /// A name typed for the list, as the person it is: the directory's one person by that
    /// name (with their usual role, unless one was chosen), else somebody new. A name
    /// several people share stays unlinked: the voice will tell which one when it is named.
    public static func resolve(name: String, roleID: String?, in directory: [Person]) -> ExpectedPerson? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let matches = directory.filter { MeetingStore.fold($0.name) == MeetingStore.fold(trimmed) }
        guard matches.count == 1, let person = matches.first else {
            return ExpectedPerson(name: trimmed, roleID: roleID)
        }
        return ExpectedPerson(name: person.name, roleID: roleID ?? person.roleID, personID: person.id)
    }

    /// Adds a person to the list unless somebody by that name or that person is there.
    public static func adding(_ person: ExpectedPerson, to list: [ExpectedPerson]) -> [ExpectedPerson] {
        let duplicate = list.contains { other in
            (person.personID != nil && other.personID == person.personID)
                || MeetingStore.fold(other.name) == MeetingStore.fold(person.name)
        }
        return duplicate ? list : list + [person]
    }

    /// Whether a voice already is this expected person: tied to their directory id, or
    /// named with their name.
    public static func isAssigned(_ person: ExpectedPerson, names: [String: String], people: [String: UUID]) -> Bool {
        if let id = person.personID, people.values.contains(id) { return true }
        let folded = MeetingStore.fold(person.name)
        return names.values.contains { MeetingStore.fold($0) == folded }
    }

    /// The expected people no voice is yet, for the question on an unknown voice: first
    /// those Quill has never heard (the ones a voice cannot be proposed as), then those it
    /// has, each group in the order the user listed them.
    public static func unassigned(_ list: [ExpectedPerson], names: [String: String], people: [String: UUID],
                                  directory: [Person]) -> [ExpectedPerson] {
        let voiced = voicedIDs(directory)
        let open = list.filter { !isAssigned($0, names: names, people: people) }
        return open.filter { !hasVoice($0, voiced) } + open.filter { hasVoice($0, voiced) }
    }

    /// Directory people on the list, for proposing voices with `expectedThreshold`.
    public static func directoryIDs(_ list: [ExpectedPerson]) -> Set<UUID> {
        Set(list.compactMap(\.personID))
    }

    /// Whether Quill keeps a voice of this person.
    public static func hasVoice(_ person: ExpectedPerson, in directory: [Person]) -> Bool {
        hasVoice(person, voicedIDs(directory))
    }

    private static func voicedIDs(_ directory: [Person]) -> Set<UUID> {
        Set(directory.filter { !($0.voices ?? []).isEmpty }.map(\.id))
    }

    private static func hasVoice(_ person: ExpectedPerson, _ voiced: Set<UUID>) -> Bool {
        person.personID.map(voiced.contains) ?? false
    }
}

extension ExpectedPeople {
    /// An entry an agent gives for the list, "Lucía" or "Lucía (Tech Lead)": the name and,
    /// when a trailing parenthesis holds one, the role as written.
    public static func parse(_ entry: String) -> (name: String, role: String?) {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") else { return (trimmed, nil) }
        let name = trimmed[..<open].trimmingCharacters(in: .whitespaces)
        let role = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
            .trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return (trimmed, nil) }
        return (name, role.isEmpty ? nil : role)
    }

    /// The catalogue's role an agent or the user named, by id or by name, ignoring case
    /// and accents.
    public static func role(_ text: String, in roles: [MeetingRole]) -> MeetingRole? {
        let folded = MeetingStore.fold(text.trimmingCharacters(in: .whitespaces))
        return roles.first { MeetingStore.fold($0.id) == folded } ?? roles.first { MeetingStore.fold($0.name) == folded }
    }
}
