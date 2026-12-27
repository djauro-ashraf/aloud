# Releasing Aloud

This document explains how **Aloud** keeps its Android app identity consistent so every future APK update installs cleanly on your phone without losing data or hitting signature-conflict errors.

## App Identity

- **Application ID / Package Name:** `dev.aloud.aloud` (configured in `android/app/build.gradle.kts`)
- **Signing Keystore (local, gitignored):** `android/app/aloud-release.jks` / `$HOME/.android/aloud-release.jks`
- **Signing Properties (local, gitignored):** `android/key.properties`
- **Key Alias:** `aloud-release`
- **Certificate SHA-1:** `48:F6:6A:F1:D7:D7:6E:57:55:8B:9D:08:E1:CA:46:1A:6A:13:0C:8C`
- **Certificate SHA-256:** `C3:EE:40:9C:73:79:3C:57:BD:3F:D1:48:F0:C8:5B:99:D9:01:39:E9:AF:DE:F9:97:81:21:43:87:DE:7D:20:17`

> **Important:** Never delete or replace the keystore or change `applicationId`. Android rejects updates if either the package ID or the signing certificate changes. The keystore is gitignored so private keys are never exposed in the public repository; an identical copy can be stored in GitHub Actions repository secrets (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`).

## Creating a New GitHub Release

**Once, before the first automated release:** add the four signing secrets under
*Settings → Secrets and variables → Actions*. The v0.3.0 run failed because they
were not there. Base64 the existing keystore (`base64 -w0 aloud-release.jks`);
do not create a new one.

1. Update `version:` in `pubspec.yaml`, run `flutter pub get`, and commit both
   `pubspec.yaml` and `pubspec.lock`. CI uses `--enforce-lockfile`.
2. Tag and push:
   ```bash
   git tag v0.3.1
   git push origin main --tags
   ```
3. `.github/workflows/release.yml` then:
   - runs `flutter analyze`, `flutter test` and the `aloud_core` tests;
   - refuses a tag that does not match `pubspec.yaml`;
   - builds the signed arm64 APK and refuses any signing certificate but ours;
   - checks the APK with `tool/verify_apk.py` (ML Kit survived R8);
   - builds and checks the universal APK the same way;
   - on an x86_64 emulator, upgrades from the previous release to that universal
     APK, starts it, then runs the native integration tests (debug build);
   - publishes both APKs and their `.sha256` files.

The emulator cannot run the arm64 file. Before announcing a release, run
this with your phone connected (it upgrades in place and keeps your library):

```bash
tool/smoke_test.sh aloud-v0.3.1-arm64.apk
```

Then check by hand: download a translation model, translate a chapter, open a
scanned PDF (OCR), and play with each voice engine you use.

## Building a Signed APK Locally

With `android/key.properties` and the keystore in place, a local release build
signs with the same identity:

```powershell
flutter build apk --release --target-platform android-arm64 --split-per-abi
python tool/verify_apk.py build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```
