import Foundation
import MCPKit
import SynthesisKit

/// What `quill-mcp` asks the running app to do: the work that needs the user's model
/// credentials, which only the app holds (DESIGN §3.4).
public enum AgentRequest: Codable, Equatable, Sendable {
    /// Synthesise a meeting with a focus (nil: the default one in Settings).
    case synthesize(meetingID: UUID, focusID: String?)
    /// Rewrite a text with a profile, found by id or name.
    case rewrite(text: String, profile: String)
    /// The apps that could hold a meeting now, and what Quill is doing.
    case meetingApps
    /// Start transcribing an app (nil: the one in a call), optionally in a language, and
    /// stop on its own when the call ends; optionally with the meeting's name and the
    /// people expected in it (J-30), and what the user wants from it (J-31).
    case startListening(appID: String?, language: String?, stopWhenCallEnds: Bool,
                        title: String? = nil, participants: [String]? = nil, context: ContextChange? = nil)
    /// What Quill is transcribing, with the last `lines` lines heard; with `since`, every
    /// line from that number on instead, so an agent following the call misses none.
    case listeningStatus(lines: Int, since: Int? = nil)
    /// Changes what a meeting is about: the one being transcribed (nil) or a saved one.
    case setMeetingContext(meetingID: UUID?, change: ContextChange)
    /// Stop transcribing and save the meeting.
    case stopListening
    /// Wait until the meeting being transcribed ends and is saved, up to `seconds`.
    case waitForMeeting(seconds: Int)

    /// The app's socket, inside its data directory.
    public static func socketPath(dataDirectory: URL) -> String {
        LocalChannel.path(named: "agent", in: dataDirectory)
    }

    /// Sends the request to the running app.
    public func send(dataDirectory: URL) async throws -> AgentReply {
        let reply = try await LocalChannel.send(try JSONEncoder().encode(self), to: Self.socketPath(dataDirectory: dataDirectory))
        return try JSONDecoder().decode(AgentReply.self, from: reply)
    }
}

/// A change to a meeting's name and context (J-31); what is nil stays as it was.
public struct ContextChange: Codable, Equatable, Sendable {
    public var title: String?
    public var description: String?
    /// Replaces the goals.
    public var goals: [String]?
    /// Added to the goals.
    public var addGoals: [String]?
    /// Goals to remove, by their number in the list (1-based) or their words.
    public var removeGoals: [String]?
    /// A focus id; "" goes back to the user's default.
    public var focusID: String?

    public init(title: String? = nil, description: String? = nil, goals: [String]? = nil, addGoals: [String]? = nil,
                removeGoals: [String]? = nil, focusID: String? = nil) {
        self.title = title
        self.description = description
        self.goals = goals
        self.addGoals = addGoals
        self.removeGoals = removeGoals
        self.focusID = focusID
    }

    public var isEmpty: Bool {
        title == nil && description == nil && goals == nil && addGoals == nil && removeGoals == nil && focusID == nil
    }

    /// The context after this change, or why it cannot be made. The title is not part of
    /// the context: whoever holds the meeting applies it. Goals are replaced first, else
    /// removed by the numbers they had before the change, then added.
    public func applied(to context: MeetingContext, focusIDs: [String]) -> Result<MeetingContext, ContextError> {
        var next = context
        if let description { next.description = MeetingContext.cleanDescription(description) }
        if let goals {
            next.replace(goals: goals)
        } else if let removeGoals {
            var doomed: Set<UUID> = []
            for wanted in removeGoals {
                let trimmed = wanted.trimmingCharacters(in: .whitespaces)
                if let number = Int(trimmed), context.goals.indices.contains(number - 1) {
                    doomed.insert(context.goals[number - 1].id)
                } else if let goal = context.goals.first(where: {
                    $0.text.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }) {
                    doomed.insert(goal.id)
                } else {
                    return .failure(ContextError("No goal “\(wanted)”. Goals are removed by their number or their exact words."))
                }
            }
            next.goals.removeAll { doomed.contains($0.id) }
        }
        if let addGoals {
            let wanted = addGoals.compactMap(MeetingContext.cleanGoal).filter { text in
                !next.goals.contains { $0.text.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            }
            if next.goals.count + Set(wanted.map { $0.lowercased() }).count > MeetingContext.maximumGoals {
                return .failure(ContextError("A meeting keeps at most \(MeetingContext.maximumGoals) goals; it has \(next.goals.count)."))
            }
            next.add(goals: addGoals)
        }
        if let focusID {
            let trimmed = focusID.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                next.focusID = nil
            } else {
                guard focusIDs.contains(trimmed) else { return .failure(ContextError("No focus with id \(trimmed).")) }
                next.focusID = trimmed
            }
        }
        return .success(next)
    }
}

/// Why a context change was refused, in words for the agent.
public struct ContextError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

extension MeetingContext {
    /// The context in a few lines, for an agent: what the meeting is about, its goals
    /// numbered, and the focus with what to watch while it runs.
    public func agentLines(focus: SynthesisFocus?) -> [String] {
        var lines: [String] = []
        if !description.isEmpty { lines.append("About: " + description) }
        if !goals.isEmpty {
            lines.append("Goals:")
            lines += goals.enumerated().map { "  \($0.offset + 1). \($0.element.text)" }
        }
        if let focus {
            lines.append("Focus: \(focus.name) (\(focus.id))" + (focus.objective.isEmpty ? "" : " — \(focus.objective)"))
            let live = focus.live.trimmingCharacters(in: .whitespacesAndNewlines)
            if !live.isEmpty { lines.append("Watch for: " + live) }
        }
        return lines
    }
}

/// The app's answer: the text, or why not.
public struct AgentReply: Codable, Equatable, Sendable {
    public var text: String?
    public var error: String?
    /// Small facts about the result, shown to the agent (focus, model, profile…).
    public var details: [String: String]

    public init(text: String? = nil, error: String? = nil, details: [String: String] = [:]) {
        self.text = text
        self.error = error
        self.details = details
    }

    public static func failure(_ message: String) -> AgentReply { AgentReply(error: message) }
}
