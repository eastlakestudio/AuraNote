import Foundation
import Observation

@MainActor
@Observable
final class MeetingSummaryGeneration {
    private var tasks: [String: Task<Void, Never>] = [:]
    private(set) var errors: [String: String] = [:]

    func isGenerating(for meetingID: String) -> Bool {
        tasks[meetingID] != nil
    }

    func start(for meetingID: String, database: DatabaseManager, refinements: [MeetingMinutesReport.Refinement] = [],
               generate: @escaping @MainActor () async throws -> String,
               didSave: @escaping @MainActor (String) -> Void) {
        guard tasks[meetingID] == nil else { return }
        errors[meetingID] = nil
        tasks[meetingID] = Task {
            do {
                try Task.checkCancellation()
                let text = try await generate()
                try Task.checkCancellation()
                guard text.contains(where: { !$0.isWhitespace }) else { throw CloudLLMError.emptyResponse }
                try database.saveMeetingMinutes(id: meetingID, summary: text, refinements: refinements)
                didSave(text)
            } catch {
                // A cancelled request may finish after a replacement has started.
                guard !Task.isCancelled else { return }
                errors[meetingID] = error.localizedDescription
            }
            tasks[meetingID] = nil
        }
    }

    func cancel(for meetingID: String) {
        tasks.removeValue(forKey: meetingID)?.cancel()
    }
}
