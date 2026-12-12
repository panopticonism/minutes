import Foundation
import MinutesCore
import Observation

/// Saved prompts: the built-in ones plus the user's own, kept in the app's preferences on this Mac.
@MainActor
@Observable
final class PromptLibrary {
    static let key = "savedPrompts"
    private(set) var prompts: [SavedPrompt]

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([SavedPrompt].self, from: data) {
            prompts = saved
        } else {
            prompts = SavedPrompt.builtIn
        }
    }

    func add(title: String, text: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        prompts.append(SavedPrompt(title: t.isEmpty ? String(body.prefix(40)) : t, text: body))
        save()
    }

    func update(_ p: SavedPrompt) {
        guard let i = prompts.firstIndex(where: { $0.id == p.id }) else { return }
        prompts[i] = p
        save()
    }

    func delete(_ id: String) {
        prompts.removeAll { $0.id == id }
        save()
    }

    func move(from: IndexSet, to: Int) {
        prompts.move(fromOffsets: from, toOffset: to)
        save()
    }

    /// Puts back any built-in prompt that was deleted (keeps the user's own and their edits).
    func restoreBuiltIns() {
        for b in SavedPrompt.builtIn where !prompts.contains(where: { $0.id == b.id }) { prompts.append(b) }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(prompts) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
