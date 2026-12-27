# Aloud 0.3.1: reliability report

Covers both reviews: issues 1–8 (reliability) and 9–14 (reader responsiveness).

**Nothing here has been run on an Android device or emulator, and no APK has been
built.** Treat this as a release candidate.

## Before you release

1. Run `flutter pub get` and commit `pubspec.lock`. Two packages were added
   (`google_mlkit_language_id`, `integration_test`); I could not reach pub.dev to
   lock them, and CI uses `--enforce-lockfile`.
2. Add the four Android signing secrets in GitHub. Their absence is why the
   v0.3.0 release run failed. Use the existing keystore.
3. Run `flutter analyze`, `flutter test`, and `flutter test integration_test` on a
   device.
4. Build a release APK, run `tool/verify_apk.py` on it, and on your phone try:
   - a model download, a translation, and importing a scanned PDF;
   - double-tapping in a PDF, including where one chapter ends and the next
     begins, then switching to text and back;
   - with a neural voice, pausing right after pressing play (it must stay silent)
     and listening across several sentences for overlapping speech.
5. For Microsoft voices, enter an Azure Speech key and region under *Voice &
   engine*.

## Where I departed from the reviews

- **Edge TTS was not updated to the new protocol.** The required "v2" token is a
  hidden-secret hash reverse-engineered from the Edge browser. It is an access
  control, not an authorized integration. The reference code is also LGPL. The
  app now uses Azure Speech: same voice ids, your own key. **You should agree with
  this product change**: without a key, those voices fall back to the device voice.
- **`MainActivity` and the shared engine were not the cause** of the missing
  plugin.
- **Pages with no text are shown**, with a "No selectable text" note, rather than
  held back: there is nothing on them to prepare.
- **"Keep each view's position" and "synchronize the views" conflict.** A view
  moves to the other's place only if you scrolled in the other; otherwise it stays
  where you left it.

## Root causes and fixes

| # | Root cause | Fix |
|---|---|---|
| 1 | Microsoft began rejecting the old Edge token around 10 October 2026 (public reports; I could not reach the service). | Azure Speech adapter, typed failures, bounded retries, MP3 completeness check. |
| 2 | In the published v0.3.0 APK, all four ML Kit registrar classes have no no-argument constructor. | R8 keep rule, kept by `tool/setup_android.dart`, checked by `tool/verify_apk.py`. |
| 3 | Script-based detection, then `auto` or English passed to providers. | On-device identification with a confidence threshold; per-document override. |
| 4 | New translator, model checks and HTTP client per batch. | Shared model store, two-translator pool, one lazy HTTP client. |
| 5 | Cache validated by paragraph count; failures cached as translations. | Text fingerprint and settings in the key; atomic writes; partial results marked. |
| 6 | No protection against stale loads. | Numbered loads, cancel, progress, place and play state kept. |
| 7 | Write counter never reset; unsynchronised trims. | Reset each pass, one trim at a time, in-use clips pinned. |
| 8 | Missing secrets; no release-mode checks. | See "Release pipeline". |
| 9 | A 10-second timeout, and any exception, marked the whole view ready. | Readiness per page; only success is ready; "view without tapping" is an explicit choice. |
| 10 | A tap extracted text, read chapter files and aligned text. | Page index built at import, saved and reused; a tap is an in-memory lookup. |
| 11 | Each view was destroyed on switching. | Both stay alive; state lives in a per-document session. |
| 12 | The open chapter was searched first; pages matched "this or later". | All chapters on the page compete by distance; exact page only; OCR keeps word positions. |
| 13 | Nothing persisted. | Versioned per-section index files, lazy and bounded, built off the UI isolate. |
| 14 | Status became "playing" before synthesis started. | A separate audible state, driven by the player. |

The stripped constructors in issue 2 are observed in your APK. The link from them
to `MissingPluginException` comes from reading the plugin's source. **Scanned-PDF
OCR was almost certainly broken in the release too**, for the same reason.

## Also found and fixed (not in either review)

- **The next sentence could be spoken over the current one.** A finished
  `just_audio` player still counts as playing, so preloading into it starts the
  clip. This follows from the library's contract; I have not heard it on a device.
- **Pausing while audio was being prepared did not stop it**, in all three
  playback paths.
- "Read from this page", on a page before the open chapter, read the open chapter
  from its start.
- Every failed synthesis also raised an unhandled error.
- Previewing a PC-server voice closed the connection the active voice was using.
- A superseded `open()` could overwrite the newer book's state.
- A half-translated long paragraph could mix translated and original text.

## Test results

| Check | Original | Now |
|---|---|---|
| Domain tests (`aloud_core`) | 177 pass | 216 pass |
| App tests that run without the Flutter engine | 45 pass | 88 pass |
| Static analysis | 2 notes | the same 2 notes |

How these were run: pub.dev and Google's servers were unreachable, so I used
Dart 3.14.5 and Flutter 3.50.4 with dependency sources from GitHub. Some versions
differ from your lockfile, `package:listen` was a stub, and tests ran on the real
`test_api` engine through a small runner. **Your `flutter analyze` and
`flutter test` are the authority.**

Not run: the 3 widget tests, 3 integration tests, both workflows, the smoke test.
The tests for the overlap, pause and overlapping-load bugs were confirmed to fail
without their fixes.

## Performance

Compiled Dart on a Linux container, synthetic text. **No phone measurements**, so
the review's p95 targets are not yet verified end to end.

Audio-cache maintenance, 3,000 sentences of 30 KB, 500 MB limit: directory scans
2,951 → 60; time in trim 101.1 s → 1.4 s.

PDF page index, 300 words a page:

| | 1,000 pages | 3,000 pages |
|---|---|---|
| Build, whole book | 0.4 s | 1.3 s |
| Size on disk | 6.3 MB | 18.9 MB |
| Load one section, p95 | 0.85 ms | 1.3 ms |
| Tap lookup, p95 | 3 µs | 5 µs |

For comparison, the old tap's alignment and search alone took 1.8 ms (p95, 1,000
pages), before counting the PDF text extraction and file reads it also did. The
new tap does none of those.

Memory, battery, view-switch time, playback start time and APK size were not
measured.

## Release pipeline

Flutter is pinned to 3.50.4 and the lockfile enforced. The release job runs the
tests, refuses a tag that does not match `pubspec.yaml` or a certificate other
than the documented one (it matches your published APK), checks both APKs, and
runs an emulator upgrade and smoke test before publishing. The emulator tests the
universal APK on x86_64, never the arm64 file.

## Remaining limitations

- The page view, view switching, reading controller, clip player adapter and new
  settings screens are type-checked but not executed by any test.
- Books imported before 0.3.1 are indexed the first time each part is viewed, so
  their pages show "Preparing" briefly, once.
- Scans imported earlier need **Re-process** to become tappable.
- Sections are indexed one at a time; a very long chapter delays the next.
- The text view shows the chapter being narrated. Browsing the PDF into another
  chapter does not move it.
- Azure Speech has been tested only against a fake server. Its free tier allows
  about 20 requests (sentences) a minute.
- Language is identified per chapter; a mixed chapter is translated from its
  dominant language.
- Cancelling a translation takes effect between batches. ML Kit reports no
  download progress.
- Old cached PDF translations are discarded and translated (on paid providers,
  billed) once more.
