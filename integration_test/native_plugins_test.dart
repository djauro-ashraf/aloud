// Runs the real ML Kit plugins on a device or emulator (needs internet):
//
//   flutter test integration_test
//
// This is a debug build, so it does not exercise R8. Release builds are
// covered by tool/verify_apk.py and tool/smoke_test.sh.
import 'package:aloud/features/translate/mlkit_translation.dart';
import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('translation model: download, check, translate, delete', (tester) async {
    final engine = OnDeviceTranslation();
    addTearDown(engine.dispose);
    await engine.models.ensure('de');
    expect(await engine.models.isDownloaded('de'), isTrue);
    final out = await MlKitProvider(engine).translate(['Guten Morgen'], from: 'de', to: 'en');
    expect(out.single.toLowerCase(), contains('morning'));
    await engine.deleteModel('de');
    expect(await engine.models.isDownloaded('de'), isFalse);
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('language identification', (tester) async {
    final engine = OnDeviceTranslation();
    addTearDown(engine.dispose);
    final found = await engine.candidates('Ceci est une phrase écrite en français pour le test.');
    expect(LanguageResolution.confident(found), 'fr');
  });
}
