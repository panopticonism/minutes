# Surface brief: Minutes app (main window, menu-bar extra, icon)

Scope: the whole macOS app UI, plus the app icon. Visitor mode: **Operate**. Code-led (no image generation in the session).

Audience and job: the owner, recording their own calls. Two uses, both first-class: beside the call in a narrow window while taking notes, or started from the menu bar and read afterwards. They often share their screen while Minutes is open. Must not look like an AI startup, and must not be corporate and grey.

## Direction contract

THESIS: Privacy made visible. Minutes is built from the inside of a confidential envelope, the dense blue line patterns banks print so nobody can read through. It refuses the category's cream notepad and its neon "AI" glow alike.

OWN-WORLD: Security-tint cobalt shell. The sidebar is a solid cobalt ground carrying a fine, low-contrast wave-line tint, with white text. The workspace is clean paper white (Light) or deep envelope ink (Dark). Ink-navy text; secondary text tinted from the blue, never grey. One stamp vermilion, only for recording and destructive actions. Speakers: Me in cobalt, as a filled label; Them in cheque green, as an outlined label. SF Pro throughout, with monospaced digits for time. Native controls everywhere.

STORY: The user sees at a glance that this is theirs and private, starts a recording discreetly, types notes beside the live record, and can draw the curtain the moment they share their screen. Afterwards they read, search, hide meetings from Claude, and find Claude's summaries.

FIRST VIEWPORT: The shell is a native split view: the tinted cobalt sidebar with the "Minutes" wordmark and a day-grouped meeting list (hidden meetings carry a tint chip), and a toolbar with Record and Curtain. The workspace shows the selected meeting: title, meta line, Summary/Notes/Transcript segmented control, and the transcript as turns with a time-and-speaker gutter beside a text column of about 68 characters. While recording: notes on the left, live transcript on the right, and a small vermilion REC stamp with elapsed time (no pulsing). Signature move: the **Privacy Curtain** (toolbar and ⌥⌘P). The tint pattern rolls down over the workspace and the sidebar titles while recording continues, and the menu-bar extra drops its timer.

FORM: Security tint, number 1 of 7 on my ordered list (security tint, subtitles, official record, darkroom, timetable, index cards, play script). seed: none (unavailable).

FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance

## Unresolved

- Whether macOS 26/27 shows a legacy .icns full-bleed, or puts it in a grey frame (an Icon Composer `.icon` may be needed).
