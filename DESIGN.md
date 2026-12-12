# Design: Security tint

Minutes is designed from the inside of a confidential envelope: the dense blue line patterns banks print so nobody can read through. Privacy is the product, so the look makes it visible. Native macOS controls everywhere; the world contributes palette, type, density and one signature move.

Dark is the primary appearance (the default, per the owner's preference). Light and Match System are in Settings > General.

## Palette (`Sources/Minutes/Design/Theme.swift`)

| Role | Light | Dark | Use |
|---|---|---|---|
| Shell (`cobalt`) | #1E3A9E | #16224F | Sidebar ground, curtain |
| Tint line | #2846AA | #1B295C | Wave pattern on the shell |
| Workspace (`paper`) | #FFFFFF | #0D1226 | Detail and recording panes, toolbar |
| Raised (`paperRaised`) | #F4F6FC | #141B36 | Notes pane while recording, quoted prompt |
| Rule | #DCE2F2 | #252E52 | Dividers, unlit meter bars |
| Ink / secondary / tertiary | #111A3D / #4C5884 / #7C86AB | #E8ECFA / #9AA6D0 / #6B77A3 | Text. Secondary is tinted from the blue, never grey |
| Accent | #2443B3 | #4A66E8 | Buttons, segmented control, sidebar selection (also `AccentColor` in `Resources/Assets.xcassets`) |
| Me | #2443B3 | #8EA6FF | Filled speaker label |
| Them | #0B7461 | #5BD2B5 | Outlined speaker label (cheque green) |
| Vermilion | #C9321A | #FF6A4D | Recording and destructive actions only |

Increase Contrast swaps in stronger secondary and tertiary inks. The sidebar list is forced to dark rendering so its text and selection stay white on the shell in both appearances.

## Type

SF Pro throughout, sized explicitly: 24 semibold titles, 14 body with 3pt line spacing, 12.5 meta lines, 11 monospaced-digit times. Transcript and summary text holds a reading measure (about 620–680pt). No display face: this is an operate surface.

## Signature: the Privacy Curtain

⌥⌘P, the toolbar envelope, or the menu-bar menu. The tint covers the whole window (sidebar titles included) while recording continues. Content underneath is disabled and hidden from accessibility, and the menu-bar timer disappears. It moves in from the top (a fade under Reduce Motion).

## Layout

Three columns, like Notes and Voice Memos: folders on the tinted shell (All Meetings, Unfiled, then the user's folders, with New Folder pinned at the bottom), meetings on the raised ground grouped by day, and the meeting itself on the workspace. Search sits in the toolbar and covers the open folder. A folder hidden from AI carries the tint chip; a meeting hidden from AI, by itself or through its folder, carries an eye-slash in its row.

**Ask** is the first row of the folders column. Selecting it swaps the two right columns: saved chats (newest first, New Chat pinned at the top) on the raised ground, and the conversation on the workspace. Answers render as markdown at reading measure, with the agent's steps ("Read folder …") in small tertiary type above them and the engine named below. The question box sits at the bottom with the engine picker and one plain line saying where the text goes; Local model is the only one marked in the Them green, because nothing leaves the Mac.

**Notes** are an open page with the caret already in it, a formatting bar above, and a prompt plus a one-line Markdown hint while empty, so it reads as writable at a glance.

## Components

- `TintPattern`: rows of 1pt sine waves, 7pt apart, alternate rows half a period out of phase.
- `TintChip`: a small swatch of tint marking a folder hidden from AI.
- `SpeakerLabel`: Me filled, Them outlined, so speaker is never colour alone.
- `RecordingStamp`: vermilion outline, REC and elapsed time. Deliberately still (no pulse) so it doesn't draw eyes on a shared screen.
- `LevelMeter`: eight bars in the speaker's colour beside its label.
- Transcript turns: speaker label and time on one line, the words below at reading measure, all on the same left edge as the meeting title. With audio the time is an accent "▶ 01:23" that plays from there.
- Meeting header buttons (`HeaderButtonStyle`): outlined on the raised ground so they hold up in Dark; Ask is the one labelled, accent button; Hide from AI fills with a light accent wash when on; More (⋯) holds Move to Folder, Show in Finder and, under a divider, Move to Trash, which always confirms.
- Notes page: plain Markdown on disk, styled as you type in an NSTextView (`NotesEditor.swift`). Headings larger with their `#` dimmed; `-` bullets drawn as accent dots and `- [ ]` as boxes (filled accent with a white tick when done, the line struck through), the marker characters kept but unseen; `**bold**` and `*italic*` with dimmed marks. Return continues a list and ends it on an empty item; Tab and Shift-Tab indent. A quiet bar above the page (Heading ⇧⌘H, Bullets ⇧⌘7, Checklist ⇧⌘L, Bold ⌘B, the same keys as Apple Notes) with Saved/Saving… at its right. No box around the page: it lines up with the meeting title, like the transcript.
- Ask's context chip: "About <meeting or folder>" above the question box when a chat was started from a meeting or folder; removable until the first question.
- Saved-prompt picker: appears above the question box while the draft starts with "/"; rows on the raised ground, the chosen one filled accent with white text; a quiet key hint below.
- Citations in answers are ordinary accent links; clicking one opens the transcript with that turn marked on a raised band.
- Speaker labels: Me filled; every other voice outlined, Them in the them colour and further voices in amber, violet, rose and teal. The label is a menu (who said this line, new speaker, rename).
- Call prompt (`CallPrompt.swift`): a 320pt card in the top-right corner, a non-activating floating panel so it never takes focus from the call; vermilion dot, "Record “<event>”?", Record (accent) and Not Now. Leaves after 60 s or when the call ends.
- Ask's send button sits inside the question box: a round button, faint when the box is empty, an accent arrow once there's a question, and a stop square (ink on paper) while an answer is being written.

## Writing

An ellipsis (…) only where it means something: a command that asks for more input before it acts (*Rename…*), work in progress (*Saving…*, *Finding speakers…*), and macOS's own *Settings…*. Not on commands that act at once or only confirm (*Move to Trash*, *Delete Folder*, *Ask About This Folder*), and not in placeholders.

## Icon

`scripts/make-icon.swift` draws it (the script is the source; no generated or stock imagery): the back of a sealed envelope, with a cobalt security-tint body, a white flap and a vermilion seal that doubles as the recording light. It writes `Resources/AppIcon.icns` and `Resources/AppIcon-1024.png`.

## Known platform trap

On macOS 27, `.fixedSize(horizontal: false, vertical: true)` on text in the detail column blanks the entire `NavigationSplitView` sidebar, including its search field. Don't use it in the detail pane; text wraps without it.

## Not yet verified visually

The live recording screen (notes plus live transcript, stamp, meters) was restyled but not captured, because capturing it means recording the room.
