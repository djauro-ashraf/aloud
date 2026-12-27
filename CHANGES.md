# Changes

## 0.3.1: reliability

**On-device translation and OCR were broken in release builds.** R8 removed the
constructors ML Kit calls by reflection. Fixed with a keep rule; `tool/verify_apk.py`
now checks every release.

**"Edge neural" stopped working in October 2026** when Microsoft began refusing
apps other than Edge. It now uses the official Azure Speech service with your own
key (free tier: 500,000 characters a month). Voices are the same, and audio
already cached is reused. Without a key, the device voice is used.

**Translation** identifies the language on the device, lets you correct it per
document, keeps partial results, can be cancelled, and no longer serves stale or
half-translated chapters from its cache.

**Also:** the audio cache no longer rescans its folder after every sentence;
previewing a PC-server voice no longer breaks the one in use; quick chapter
changes can't show the wrong chapter.

**PDF page view.** Word positions are indexed at import and saved, so a double
tap is a lookup. A page stays covered until it can be tapped, and a failure says
so. Switching between pages and text keeps zoom, scroll position and playback.
Scanned PDFs keep their recognised word positions (re-process older scans).

**Playback** shows "Preparing audio" until sound starts. Pausing during
preparation now stays paused, and preloading can no longer play the next sentence
over the current one. "Read from this page" reads that page, not a later one or
the start of the open chapter. After you scroll away, the page view stays put
until you tap the "back to the spoken sentence" button, tap a sentence or press
play.

## Round 3: more real-world books

Found by running two more files through the app's real code: a 216-page light
novel PDF (PDFium text, the app's cleaner and page matcher) and a 55-chapter
EPUB (the app's real `EpubImporter`).

**Wrong line highlighted when a line repeats (PDF).** Blocks were matched to the
page independently, so a line that occurs twice ("Huh?", "I nod.", a TOC entry
and its heading) was always found at its first occurrence, and a short line could
settle on a near-duplicate. Blocks are now matched in reading order, each after
the previous one, and a short block must match word for word. Blocks matched out
of reading order: novel 5.7% to 0%, report 11.1% to 0%.

**Headings lost their number (PDF).** A superscript ordinal ("1<sup>st</sup>
Time") reaches the text as `1` and `st Time`; the lone `1` was deleted as a page
number. The pair is now joined into one heading (`1st Time`, `27,753rd Time`).
Site watermarks on a few pages (`OceanofPDF.com`) are removed.

**EPUB.** A watermark opening and closing every chapter was read aloud 55 times;
blank paragraphs that separate scenes were ignored. Repeated chapter-edge
boilerplate is removed and blank separators become scene breaks (kept only when
blank paragraphs are rare in the book, so books that use them as spacing are
unaffected). Re-add an EPUB to benefit; only PDFs have *Re-process*.

**Smaller:** a tap on a dense dialogue page resolves about 7x faster (page words
are tokenised once, not per block); a page outline is no longer drawn for a line
that is only punctuation (`...`).

**Verified**: 177 core tests pass with 0 lint issues; narrator 15, highlight 9,
saved URLs 4, `Doc.textVersion` 5. Importers analysed against the real `html`,
`archive` and `xml` packages; no new diagnostic anywhere in the project versus
your original. `PdfCleanup.version` is now 3, so PDFs prepared earlier are
offered a re-process again.
**Not verified here**: the app was not built or run on a device.

---

## Round 2: reliability on real PDFs

Found by running a real 51-page report through the same PDFium text extraction
the app uses, then through `PdfCleanup` and the page matcher.

**Root cause of the flaky double-tap and the "whole previous page" highlight.**
The cleaner glued the acknowledgement, the whole table of contents and the lists
of figures/tables into one 13,055-character paragraph spanning six pages. Its
sentences could not be located, so the view outlined the page the block started
on, and taps on pages past the matcher's reach found nothing. It was not a timing
problem, though the page is now also kept covered until it is ready.

**Cleaner (`aloud_core`)**
- Running heads whose tail changes per section, roman-numbered footers, and
  identical heads on a few pages are removed. A footer glued onto a line by
  PDFium's removed-hyphen marker is split off.
- Dot-leader table-of-contents entries become one clean line each.
- Headings, bullets and captions start their own paragraph; a paragraph never
  spans more than two pages; PDFium control characters and private-use glyphs
  are removed.
- On the test report: longest paragraph 13,055 → 2,088 characters, 0 header or
  footer leftovers, 99.85% of words locatable on their page.

**Existing books**: a PDF imported earlier keeps its old paragraphs. The reader
offers a one-time **Re-process** (also in the menu as *Re-process text*); the
place is kept by page. Nothing is replaced unless the new text was fully built.

**Ready before use**: the PDF view stays behind "Preparing pages…" until the
viewer, page text and block positions near the reading position are ready, then
keeps the pages ahead prepared while scrolling. A slow tap shows a progress bar
instead of a premature "no text" message. A failed page load is never cached.

**Player bar**: the seek slider and the forward-10-seconds icon (which actually
skipped a sentence) are gone. Sentence skips use matching chevrons, paragraph
skips keep their icons, and a read-only line shows the position
("Page 12 of 51 · 23%"). The page outline for an unlocated sentence now appears
only when nothing of its block can be found.

**Verified**: 149 core tests pass with 0 lint issues (67 new across both rounds);
narrator 15, highlight 9, saved URLs 4, `Doc.textVersion` 5. `dart analyze` with
the project's lint rules against the real Flutter, material_ui, Riverpod, pdfrx
and go_router sources reports no new issue anywhere in the project.
**Not verified here**: the app was not built or run on a device.

**Try**: re-process the report PDF, double-tap in the table of contents and on
the first pages; headers/footers should no longer be read.

---

## Round 1: PDF highlighting, word highlight, tap-to-read, web quick-save

Restores the parts of the old app that mattered most for daily use, without
reintroducing the old code's complexity. See `docs/FEATURE_MAP.md` for the
old → new mapping and `docs/ARCHITECTURE.md` ("Highlighting") for the design.

## What you get

**PDF page view** (`lib/features/reader/pdf_reader_view.dart`)
- Sentence highlight drawn on the real page, one box per line.
- Word outline with the device voice. Neural voices mark the sentence only.
- Double-tap a word → reads from its sentence, in any chapter (the old
  `page ~/ 25` guess was wrong for PDFs split by headings).
- Follows the speaker; pauses for 4 s after you scroll or tap.
- Page-number quick-scroll handle; "Read from this page" button.
- Scanned pages (no text layer): the page is outlined instead of the sentence.

**Text view**: first tap marks a sentence, second tap reads from it (the old
double-tap behaviour). Word highlight with the device voice.

**Highlight & tapping sheet** (Appearance sheet, or the ✎ button in PDF view):
Both / Sentence / Word / Off, word style, tap mode (double / single / off), PDF
colour, outline thickness, padding, vertical offset. It states plainly what the
current voice can highlight.

**Web quick-save** (`lib/features/web_import/browser_page.dart`)
Browse & save → **Save** → **Next** → **Save** …, without leaving the page.
Every Save reads the live page and adds it as the next chapter of *one* book.
Also: "Browse & add chapters" in a web book's menu, rename book, start a new
book, optional auto-open of the next chapter, duplicate-page protection.

## Word highlight: why only the device voice
Neural engines synthesise a whole sentence into one audio file; they cannot say
which word is being spoken. Rather than guess, they highlight the sentence.

## Verified here
- `aloud_core`: 131 tests pass, 0 lint issues (49 new tests).
- App tests that need no device: narrator 15/15 (3 new, covering word events
  and the "neural = no word events" guarantee), highlight 9/9, saved URLs 4/4.
- `dart analyze` with the project's own lint rules against the real Flutter,
  `material_ui`, Riverpod, pdfrx, go_router and webview_flutter sources:
  0 issues in every changed file, and 0 new issues anywhere else in the project.

## NOT verified here (no Flutter toolchain, no device)
The app was not built or run. Please run:

    flutter pub get && flutter analyze && flutter test
    (cd packages/aloud_core && dart test)

## Device checklist
1. PDF with the device voice: sentence + word marked; word moves as it speaks.
2. Same PDF with a neural voice: sentence only; the Highlight sheet says why.
3. Double-tap a word on another chapter's page → reading starts there.
4. Scroll while listening → view stays put ~4 s, then follows again.
5. A PDF with emoji / a scanned PDF: no crash; scanned page gets an outline.
6. Highlight sliders move the highlight live; "Reset PDF highlight" restores it.
7. Browser: Save, Next, Save → one book with 2 chapters; Save twice on one
   page → "Already saved".
8. If highlights sit slightly high/low on some PDFs, use "Move highlight".

## Known gaps (also in docs/ROADMAP.md)
Password-protected PDFs, reviewing removed headers/footers, one-step "skip this
sentence" rule from the reader. These regressed from the old app and are not
part of this change.
