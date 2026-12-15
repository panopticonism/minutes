import Foundation
import FoundationModels
import MinutesCore

/// Makes chapters with Apple's on-device language model: nothing leaves the Mac. The model reads a few
/// thousand words at a time, so the transcript goes through a window at a time (see ChapterPlanner).
enum ChapterMaker {
    @Generable
    struct Found {
        @Guide(description: "Where the conversation turns to a new subject, in order")
        var chapters: [Start]
    }

    @Generable
    struct Start {
        @Guide(description: "The number at the start of the line where this subject begins")
        var line: Int
        @Guide(description: "A short title naming the subject, 2 to 5 words, like 'Q3 launch date' or 'Hiring plan'")
        var title: String
    }

    @Generable
    struct FirstLine {
        @Guide(description: "The number at the start of the first line about the new subject")
        var line: Int
    }

    /// Why chapters can't be made on this Mac right now, or nil when they can.
    static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.appleIntelligenceNotEnabled):
            "Chapters use Apple Intelligence, which is turned off. Turn it on in System Settings → Apple Intelligence & Siri."
        case .unavailable(.modelNotReady):
            "Apple Intelligence is still getting ready on this Mac. Try again in a few minutes."
        case .unavailable(.deviceNotEligible):
            "Chapters need Apple Intelligence, which this Mac doesn't support."
        case .unavailable:
            "Apple Intelligence isn't available on this Mac right now."
        }
    }

    private static let instructions = """
    You divide meeting transcripts into chapters by subject, so people can find their way around a long \
    meeting. A chapter covers one subject and usually lasts several minutes; small talk and asides belong \
    to the chapter around them. Each transcript line starts with its number, then the time and who spoke. \
    Name each subject plainly, from the words used in the meeting. Don't invent subjects that weren't discussed.
    """

    /// Chapters for a transcript. `progress` gets the fraction done after each window.
    static func chapters(for segments: [Segment], names: @escaping (String) -> String,
                         progress: @escaping @MainActor (Double) -> Void) async throws -> [Chapter] {
        let lines = ChapterPlanner.lines(segments, names: names)
        var guesses: [ChapterPlanner.Guess] = []
        var previous: String?
        var start = 0
        while start < lines.count {
            let window = ChapterPlanner.window(lines, from: start)
            // A new session per window: the model's context only holds one window at a time.
            let session = LanguageModelSession(instructions: instructions)
            var prompt = ""
            if let previous {
                prompt += "The part of the meeting before these lines was about “\(previous)”. If the first lines continue that subject, don't start a chapter there.\n\n"
            }
            prompt += "Transcript lines \(window.first!.number) to \(window.last!.number):\n\n"
            prompt += window.map(\.text).joined(separator: "\n")
            prompt += "\n\nList where each new subject starts in these lines."
            let found = try await session.respond(to: prompt, generating: Found.self,
                                                  options: GenerationOptions(temperature: 0.2)).content
            let step = ChapterPlanner.advance(window: window,
                                              guesses: found.chapters.map { ChapterPlanner.Guess(line: $0.line, title: $0.title) },
                                              isLast: window.endIndex == lines.count, previous: previous)
            guesses += step.keep
            previous = step.previous
            start = step.next
            await progress(0.7 * Double(start) / Double(lines.count))
        }

        // The model names subjects well but is loose about the exact line: look again around each start.
        guesses = ChapterPlanner.ordered(guesses)
        for i in guesses.indices.dropFirst() {
            let around = ChapterPlanner.neighbourhood(of: i, in: guesses, lines: lines)
            let session = LanguageModelSession(instructions: instructions)
            let prompt = """
            Earlier in the meeting the subject was “\(guesses[i - 1].title)”. Then it turns to “\(guesses[i].title)”.

            \(around.map(\.text).joined(separator: "\n"))

            Which of these lines is the first one about “\(guesses[i].title)”?
            """
            if let found = try? await session.respond(to: prompt, generating: FirstLine.self,
                                                      options: GenerationOptions(temperature: 0)).content,
               around.indices.contains(found.line) {
                guesses[i].line = found.line
            }
            await progress(0.7 + 0.3 * Double(i) / Double(guesses.count))
        }
        return ChapterPlanner.chapters(from: guesses, lines: lines)
    }
}
