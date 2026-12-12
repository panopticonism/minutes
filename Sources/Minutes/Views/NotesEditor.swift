import AppKit
import SwiftUI

// The notes page: a plain-text Markdown file, shown styled as you type (headings, bullets, to-dos,
// bold, italic, code), with list continuation, clickable checkboxes and a small formatting bar.
// The file on disk stays ordinary Markdown, so AI tools and exports read it unchanged.

/// Lets the formatting bar reach the text view.
@MainActor
final class NotesController {
    weak var textView: NotesTextView?

    func apply(_ format: NotesFormat) {
        textView?.apply(format)
    }

    func focus() {
        guard let tv = textView, let window = tv.window else { return }
        window.makeFirstResponder(tv)
    }
}

enum NotesFormat: CaseIterable {
    case heading, bullet, checklist, bold

    var title: String {
        switch self {
        case .heading: "Heading"
        case .bullet: "Bulleted List"
        case .checklist: "Checklist"
        case .bold: "Bold"
        }
    }

    var symbol: String {
        switch self {
        case .heading: "textformat.size"
        case .bullet: "list.bullet"
        case .checklist: "checklist"
        case .bold: "bold"
        }
    }

    /// The same shortcuts Apple Notes uses, where it has one.
    var shortcut: KeyboardShortcut {
        switch self {
        case .heading: KeyboardShortcut("h", modifiers: [.command, .shift])
        case .bullet: KeyboardShortcut("7", modifiers: [.command, .shift])
        case .checklist: KeyboardShortcut("l", modifiers: [.command, .shift])
        case .bold: KeyboardShortcut("b", modifiers: .command)
        }
    }

    var shortcutText: String {
        switch self {
        case .heading: "⇧⌘H"
        case .bullet: "⇧⌘7"
        case .checklist: "⇧⌘L"
        case .bold: "⌘B"
        }
    }
}

/// The notes page with its formatting bar. `compact` is the narrow pane beside a live recording.
struct NotesEditor: View {
    @Binding var text: String
    var placeholder = "Start typing your notes…"
    var focusOnAppear = true
    var compact = false
    /// Shown at the right of the bar, e.g. "Saved".
    var status: String?

    @State private var controller = NotesController()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: compact ? 2 : 4) {
                ForEach(NotesFormat.allCases, id: \.self) { f in
                    Button { controller.apply(f) } label: {
                        Image(systemName: f.symbol)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(NotesBarButtonStyle())
                    .keyboardShortcut(f.shortcut)
                    .help("\(f.title) (\(f.shortcutText))")
                    .accessibilityLabel(f.title)
                }
                Spacer(minLength: 8)
                if let status {
                    Text(status)
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Palette.inkTertiary)
                        .lineLimit(1)
                }
            }
            .padding(.bottom, 2)
            MarkdownTextView(text: $text, placeholder: placeholder, controller: controller,
                             fontSize: compact ? 13.5 : 15, focusOnAppear: focusOnAppear)
        }
    }
}

private struct NotesBarButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering || configuration.isPressed ? Palette.ink : Palette.inkSecondary)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(configuration.isPressed ? Palette.rule : (hovering ? Palette.paperRaised : .clear))
            )
            .onHover { hovering = $0 }
    }
}

// MARK: - The text view

struct MarkdownTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var controller: NotesController
    var fontSize: CGFloat
    var focusOnAppear: Bool

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = NotesTextView(frame: .zero)
        tv.baseSize = fontSize
        tv.placeholder = placeholder
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 0, height: 10)
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.insertionPointColor = NSColor(Palette.accent)
        tv.setAccessibilityLabel("Notes")
        tv.delegate = context.coordinator
        tv.string = text
        tv.restyle()

        scroll.documentView = tv
        controller.textView = tv
        if focusOnAppear {
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NotesTextView else { return }
        controller.textView = tv
        context.coordinator.text = $text
        if tv.string != text { // replaced from outside, e.g. another meeting loaded
            tv.string = text
            tv.restyle()
        }
        if tv.baseSize != fontSize { tv.baseSize = fontSize; tv.restyle() }
        if tv.placeholder != placeholder { tv.placeholder = placeholder; tv.needsDisplay = true }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NotesTextView else { return }
            tv.restyle()
            if text.wrappedValue != tv.string { text.wrappedValue = tv.string }
        }
    }
}

/// NSTextView that styles Markdown in place and handles lists and checkboxes.
final class NotesTextView: NSTextView {
    var baseSize: CGFloat = 15
    var placeholder = ""

    // MARK: Styling

    private var ink: NSColor { NSColor(Palette.ink) }
    private var secondary: NSColor { NSColor(Palette.inkSecondary) }
    private var tertiary: NSColor { NSColor(Palette.inkTertiary) }
    private var accent: NSColor { NSColor(Palette.accent) }

    private func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular, italic: Bool = false, mono: Bool = false) -> NSFont {
        var f = mono ? NSFont.monospacedSystemFont(ofSize: size * 0.92, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        if italic { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
        return f
    }

    private func paragraph(indent: CGFloat = 0, spacingBefore: CGFloat = 0) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = baseSize * 0.28
        p.paragraphSpacing = baseSize * 0.2
        p.paragraphSpacingBefore = spacingBefore
        p.headIndent = indent
        return p
    }

    private static let heading = try! NSRegularExpression(pattern: "^(#{1,3})[ \\t]+\\S.*$")
    private static let listItem = try! NSRegularExpression(pattern: "^([ \\t]*)([-*+]|\\d+[.)])[ \\t]+(\\[[ xX]\\][ \\t]+)?")
    private static let quote = try! NSRegularExpression(pattern: "^>[ \\t]?")
    private static let bold = try! NSRegularExpression(pattern: "(\\*\\*|__)(?=\\S)(.+?)(?<=\\S)\\1")
    private static let italic = try! NSRegularExpression(pattern: "(?<![*_\\w])([*_])(?=\\S)([^*_\\n]+?)(?<=\\S)\\1(?![*_\\w])")
    private static let code = try! NSRegularExpression(pattern: "`([^`\\n]+)`")

    /// Re-applies styles to the whole note. Notes are short, so this is cheap, and it only changes
    /// attributes, never the text, so the selection and undo history are untouched.
    func restyle() {
        guard let storage = textStorage else { return }
        let s = storage.string as NSString
        let all = NSRange(location: 0, length: s.length)
        storage.beginEditing()
        storage.setAttributes([.font: font(baseSize), .foregroundColor: ink, .paragraphStyle: paragraph()], range: all)

        s.enumerateSubstrings(in: all, options: [.byParagraphs, .substringNotRequired]) { _, line, _, _ in
            if let m = Self.heading.firstMatch(in: s as String, range: line) {
                let level = m.range(at: 1).length
                let size = [self.baseSize * 1.55, self.baseSize * 1.3, self.baseSize * 1.12][level - 1]
                storage.addAttributes([.font: self.font(size, .semibold),
                                       .paragraphStyle: self.paragraph(spacingBefore: self.baseSize * (line.location == 0 ? 0 : 0.35))], range: line)
                storage.addAttribute(.foregroundColor, value: self.tertiary,
                                     range: NSRange(location: line.location, length: level + 1))
                return
            }
            if let m = Self.listItem.firstMatch(in: s as String, range: line) {
                let marker = NSRange(location: m.range.location, length: m.range.length)
                let base = self.font(self.baseSize)
                var width = (s.substring(with: marker) as NSString).size(withAttributes: [.font: base]).width
                let dashed = Self.isDash(s.substring(with: m.range(at: 2)))
                if let drawn = self.checkboxRange(m, in: s) {
                    // Squeeze the unseen "- [ ]" to the drawn box's width, so the text starts just after
                    // the box and doesn't shift when it's ticked ("x" is wider than a space).
                    let natural = (s.substring(with: drawn) as NSString).size(withAttributes: [.font: base]).width
                    let target = (base.capHeight * 1.32).rounded() + 2
                    storage.addAttribute(.kern, value: (target - natural) / CGFloat(drawn.length), range: drawn)
                    width += target - natural
                }
                storage.addAttribute(.paragraphStyle, value: self.paragraph(indent: width), range: line)
                // Dashes and [ ] are drawn as dots and boxes (see drawMarkers); the characters stay, unseen.
                storage.addAttribute(.foregroundColor, value: dashed ? NSColor.clear : self.accent, range: m.range(at: 2))
                if !dashed { storage.addAttribute(.font, value: self.font(self.baseSize, .semibold), range: m.range(at: 2)) }
                let box = m.range(at: 3)
                if box.location != NSNotFound, dashed {
                    storage.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: box.location, length: 3))
                    let done = s.substring(with: NSRange(location: box.location + 1, length: 1)).lowercased() == "x"
                    let rest = NSRange(location: box.location + box.length, length: NSMaxRange(line) - box.location - box.length)
                    if done, rest.length > 0 {
                        storage.addAttributes([.foregroundColor: self.tertiary,
                                               .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                               .strikethroughColor: self.tertiary], range: rest)
                    }
                }
            } else if let m = Self.quote.firstMatch(in: s as String, range: line) {
                storage.addAttributes([.foregroundColor: self.secondary, .font: self.font(self.baseSize, italic: true)], range: line)
                storage.addAttribute(.foregroundColor, value: self.accent, range: m.range)
            }
            for m in Self.bold.matches(in: s as String, range: line) {
                storage.addAttribute(.font, value: self.font(self.baseSize, .bold), range: m.range(at: 2))
                storage.addAttribute(.foregroundColor, value: self.tertiary, range: m.range(at: 1))
                storage.addAttribute(.foregroundColor, value: self.tertiary,
                                     range: NSRange(location: NSMaxRange(m.range) - m.range(at: 1).length, length: m.range(at: 1).length))
            }
            for m in Self.italic.matches(in: s as String, range: line) {
                storage.addAttribute(.font, value: self.font(self.baseSize, italic: true), range: m.range(at: 2))
                storage.addAttribute(.foregroundColor, value: self.tertiary, range: m.range(at: 1))
                storage.addAttribute(.foregroundColor, value: self.tertiary, range: NSRange(location: NSMaxRange(m.range) - 1, length: 1))
            }
            for m in Self.code.matches(in: s as String, range: line) {
                storage.addAttributes([.font: self.font(self.baseSize, mono: true),
                                       .backgroundColor: NSColor(Palette.paperRaised)], range: m.range)
            }
        }
        storage.endEditing()
        typingAttributes = [.font: font(baseSize), .foregroundColor: ink, .paragraphStyle: paragraph()]
        needsDisplay = true
    }

    // MARK: Placeholder

    private static func isDash(_ marker: String) -> Bool { marker == "-" || marker == "*" || marker == "+" }

    /// A list line's drawn checkbox: from its dash to the end of [ ], when it has one.
    private func checkboxRange(_ m: NSTextCheckingResult, in s: NSString) -> NSRange? {
        let box = m.range(at: 3)
        guard box.location != NSNotFound, Self.isDash(s.substring(with: m.range(at: 2))) else { return nil }
        return NSRange(location: m.range(at: 2).location, length: box.location + 3 - m.range(at: 2).location)
    }

    /// Where a character sits: its x, and the y of its baseline, in view coordinates.
    private func glyphPosition(_ i: Int) -> (x: CGFloat, baseline: CGFloat)? {
        guard let lm = layoutManager else { return nil }
        let g = lm.glyphIndexForCharacter(at: i)
        guard g < lm.numberOfGlyphs else { return nil }
        let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let loc = lm.location(forGlyphAt: g)
        return (frag.minX + loc.x + textContainerOrigin.x, frag.minY + loc.y + textContainerOrigin.y)
    }

    /// Dots for bullets, boxes for to-dos (filled with a tick when done).
    private func drawMarkers() {
        let s = string as NSString
        let base = font(baseSize)
        s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: [.byParagraphs, .substringNotRequired]) { _, line, _, _ in
            guard let m = Self.listItem.firstMatch(in: s as String, range: line),
                  Self.isDash(s.substring(with: m.range(at: 2))),
                  let pos = self.glyphPosition(m.range(at: 2).location) else { return }
            let mid = pos.baseline - base.capHeight / 2
            if let box = self.checkboxRange(m, in: s) {
                let done = s.substring(with: NSRange(location: NSMaxRange(box) - 2, length: 1)).lowercased() == "x"
                let side = (base.capHeight * 1.32).rounded()
                let r = NSRect(x: pos.x, y: mid - side / 2, width: side, height: side)
                let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: 4, yRadius: 4)
                if done {
                    self.accent.setFill(); path.fill()
                    let tick = NSBezierPath()
                    tick.move(to: NSPoint(x: r.minX + side * 0.26, y: r.midY + side * 0.02))
                    tick.line(to: NSPoint(x: r.minX + side * 0.43, y: r.midY + side * 0.19))
                    tick.line(to: NSPoint(x: r.minX + side * 0.75, y: r.midY - side * 0.2))
                    tick.lineWidth = 1.8; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
                    NSColor.white.setStroke(); tick.stroke()
                } else {
                    path.lineWidth = 1.5
                    self.secondary.setStroke(); path.stroke()
                }
            } else {
                let d = (self.baseSize * 0.3).rounded()
                let width = (s.substring(with: m.range(at: 2)) as NSString).size(withAttributes: [.font: base]).width
                let dot = NSRect(x: pos.x + width / 2 - d / 2, y: pos.baseline - base.xHeight / 2 - d / 2, width: d, height: d)
                self.accent.setFill()
                NSBezierPath(ovalIn: dot).fill()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawMarkers()
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let hint = NSMutableAttributedString(string: placeholder, attributes: [
            .font: font(baseSize), .foregroundColor: tertiary, .paragraphStyle: paragraph()])
        hint.append(NSAttributedString(string: "\n\nType # for a heading, - for a bullet, [ ] for a to-do. Or use the buttons above.", attributes: [
            .font: font(baseSize * 0.82), .foregroundColor: tertiary.withAlphaComponent(0.75)]))
        hint.draw(at: NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y))
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    // MARK: Lists

    private var currentLineRange: NSRange {
        (string as NSString).lineRange(for: NSRange(location: selectedRange().location, length: 0))
    }

    /// Return on a list line starts the next item; on an empty item it ends the list.
    override func insertNewline(_ sender: Any?) {
        let s = string as NSString
        let sel = selectedRange()
        let line = s.lineRange(for: NSRange(location: sel.location, length: 0))
        let content = s.substring(with: line).trimmingCharacters(in: .newlines)
        guard sel.length == 0,
              let m = Self.listItem.firstMatch(in: content, range: NSRange(location: 0, length: (content as NSString).length))
        else { return super.insertNewline(sender) }

        let prefix = (content as NSString).substring(with: m.range)
        if (content as NSString).length == m.range.length { // empty item: end the list
            replace(NSRange(location: line.location, length: (content as NSString).length), with: "")
            return
        }
        var next = (content as NSString).substring(with: m.range(at: 1))
        let marker = (content as NSString).substring(with: m.range(at: 2))
        if let n = Int(marker.dropLast()) { next += "\(n + 1)\(marker.last!)" } else { next += marker }
        next += " "
        if m.range(at: 3).location != NSNotFound { next += "[ ] " }
        _ = prefix
        insertText("\n" + next, replacementRange: sel)
    }

    /// Tab and Shift-Tab indent and outdent list items.
    override func insertTab(_ sender: Any?) {
        let line = currentLineRange
        let content = (string as NSString).substring(with: line)
        guard Self.listItem.firstMatch(in: content, range: NSRange(location: 0, length: (content as NSString).length)) != nil
        else { return super.insertTab(sender) }
        let sel = selectedRange()
        replace(NSRange(location: line.location, length: 0), with: "  ")
        setSelectedRange(NSRange(location: sel.location + 2, length: sel.length))
    }

    override func insertBacktab(_ sender: Any?) {
        let line = currentLineRange
        let content = (string as NSString).substring(with: line)
        let spaces = content.prefix(2).prefix { $0 == " " }.count
        guard spaces > 0 else { return super.insertBacktab(sender) }
        let sel = selectedRange()
        replace(NSRange(location: line.location, length: spaces), with: "")
        setSelectedRange(NSRange(location: max(line.location, sel.location - spaces), length: sel.length))
    }

    // MARK: Checkboxes

    /// Clicking a [ ] ticks it, and clicking [x] unticks it.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let box = checkbox(at: point) {
            let s = string as NSString
            let mark = NSRange(location: NSMaxRange(box) - 2, length: 1)
            let done = s.substring(with: mark).lowercased() == "x"
            replace(mark, with: done ? " " : "x")
            return
        }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let lm = layoutManager, let tc = textContainer else { return }
        let s = string as NSString
        s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: [.byParagraphs, .substringNotRequired]) { _, line, _, _ in
            guard let m = Self.listItem.firstMatch(in: s as String, range: line), let box = self.checkboxRange(m, in: s) else { return }
            let glyphs = lm.glyphRange(forCharacterRange: box, actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            rect.origin.x += self.textContainerOrigin.x
            rect.origin.y += self.textContainerOrigin.y
            self.addCursorRect(rect.insetBy(dx: -2, dy: -2), cursor: .pointingHand)
        }
    }

    private func checkbox(at point: NSPoint) -> NSRange? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyph = lm.glyphIndex(for: p, in: tc, fractionOfDistanceThroughGlyph: &fraction)
        let i = lm.characterIndexForGlyph(at: glyph)
        let s = string as NSString
        guard i < s.length else { return nil }
        let line = s.lineRange(for: NSRange(location: i, length: 0))
        guard let m = Self.listItem.firstMatch(in: s as String, range: line), let box = checkboxRange(m, in: s) else { return nil }
        let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: box, actualCharacterRange: nil), in: tc)
        return rect.insetBy(dx: -3, dy: -3).contains(p) ? box : nil
    }

    // MARK: Formatting commands

    func apply(_ format: NotesFormat) {
        window?.makeFirstResponder(self)
        switch format {
        case .heading: toggleLinePrefix("# ", matching: "^#{1,3}[ \\t]+")
        case .bullet: toggleLinePrefix("- ", matching: "^[-*+][ \\t]+(?!\\[[ xX]\\])")
        case .checklist: toggleLinePrefix("- [ ] ", matching: "^[-*+][ \\t]+\\[[ xX]\\][ \\t]+")
        case .bold: wrapSelection("**")
        }
    }

    /// Adds the prefix to each selected line, or removes it if every line has it already. A line that
    /// has a different list or heading marker gets it swapped.
    private func toggleLinePrefix(_ prefix: String, matching pattern: String) {
        let s = string as NSString
        let lines = s.lineRange(for: selectedRange())
        let block = s.substring(with: lines)
        let hasNewline = block.hasSuffix("\n")
        var rows = block.components(separatedBy: "\n")
        if hasNewline { rows.removeLast() }
        let own = try! NSRegularExpression(pattern: pattern)
        let any = try! NSRegularExpression(pattern: "^(#{1,3}[ \\t]+|[-*+][ \\t]+(\\[[ xX]\\][ \\t]+)?|\\d+[.)][ \\t]+)")
        let has = { (r: String) in own.firstMatch(in: r, range: NSRange(location: 0, length: (r as NSString).length)) != nil }
        let removing = rows.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.allSatisfy(has) && !rows.allSatisfy { $0.isEmpty }
        let out = rows.map { row -> String in
            let indent = String(row.prefix { $0 == " " || $0 == "\t" })
            var body = String(row.dropFirst(indent.count))
            if let m = any.firstMatch(in: body, range: NSRange(location: 0, length: (body as NSString).length)) {
                body = (body as NSString).substring(from: m.range.length)
            }
            if removing || (row.trimmingCharacters(in: .whitespaces).isEmpty && rows.count > 1) { return indent + body }
            return (prefix == "# " ? "" : indent) + prefix + body
        }.joined(separator: "\n") + (hasNewline ? "\n" : "")
        replace(lines, with: out)
        let end = lines.location + (out as NSString).length - (hasNewline ? 1 : 0)
        setSelectedRange(rows.count == 1 ? NSRange(location: end, length: 0)
                                         : NSRange(location: lines.location, length: end - lines.location))
    }

    private func wrapSelection(_ marks: String) {
        let sel = selectedRange()
        let s = string as NSString
        let n = (marks as NSString).length
        if sel.length == 0 {
            replace(sel, with: marks + marks)
            setSelectedRange(NSRange(location: sel.location + n, length: 0))
            return
        }
        let picked = s.substring(with: sel)
        // Marks just outside the selection (the state right after wrapping): take them off.
        if sel.location >= n, NSMaxRange(sel) + n <= s.length,
           s.substring(with: NSRange(location: sel.location - n, length: n)) == marks,
           s.substring(with: NSRange(location: NSMaxRange(sel), length: n)) == marks {
            replace(NSRange(location: sel.location - n, length: sel.length + 2 * n), with: picked)
            setSelectedRange(NSRange(location: sel.location - n, length: sel.length))
            return
        }
        if picked.hasPrefix(marks), picked.hasSuffix(marks), (picked as NSString).length >= 2 * n {
            let inner = (picked as NSString).substring(with: NSRange(location: n, length: (picked as NSString).length - 2 * n))
            replace(sel, with: inner)
            setSelectedRange(NSRange(location: sel.location, length: (inner as NSString).length))
        } else {
            replace(sel, with: marks + picked + marks)
            setSelectedRange(NSRange(location: sel.location + n, length: sel.length))
        }
    }

    /// Replaces text the way typing does, so it can be undone and the binding hears about it.
    private func replace(_ range: NSRange, with text: String) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        didChangeText()
    }
}
