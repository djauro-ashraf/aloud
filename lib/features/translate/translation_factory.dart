import 'package:aloud_core/aloud_core.dart';
import 'package:http/http.dart' as http;

import '../../data/repositories/settings_repository.dart';
import 'mlkit_translation.dart';
import 'translation_providers.dart';
import 'translation_service.dart';

/// Metadata for the settings screen (no instances, no network).
final class ProviderInfo {
  const ProviderInfo(this.id, this.label, this.blurb, {this.secrets = const [], this.offline = false});

  final String id;
  final String label;
  final String blurb;

  /// Secret keys the user must provide, with field labels.
  final List<(String key, String label)> secrets;
  final bool offline;
}

abstract final class TranslationProviders {
  static const infos = <ProviderInfo>[
    ProviderInfo('mlkit', 'On-device (ML Kit)', 'Free and private. Downloads ~30 MB per language once.', offline: true),
    ProviderInfo('mymemory', 'MyMemory', 'Free, no account. Slow and limited for long books.'),
    ProviderInfo('deepl', 'DeepL', 'High-quality. Free API key available.',
        secrets: [(SecretKeys.deepl, 'DeepL API key')]),
    ProviderInfo('google', 'Google Cloud Translation', 'Needs a Google Cloud API key.',
        secrets: [(SecretKeys.google, 'API key')]),
    ProviderInfo('azure', 'Microsoft Translator', 'Free tier available in Azure.',
        secrets: [(SecretKeys.azure, 'Subscription key'), (SecretKeys.azureRegion, 'Region (e.g. westeurope)')]),
    ProviderInfo('libre', 'LibreTranslate', 'Self-hosted or public instance.',
        secrets: [(SecretKeys.libreUrl, 'Server URL'), (SecretKeys.libreKey, 'API key (optional)')]),
    ProviderInfo('openai', 'OpenAI', 'Natural, context-aware literary translation.',
        secrets: [(SecretKeys.openAi, 'OpenAI API key')]),
    ProviderInfo('gemini', 'Google Gemini', 'Natural translation with a generous free tier.',
        secrets: [(SecretKeys.gemini, 'Gemini API key')]),
  ];

  static ProviderInfo info(String id) => infos.firstWhere((i) => i.id == id, orElse: () => infos.first);
}

/// Builds providers from the stored settings and owns the one HTTP client the
/// online providers share.
final class AppTranslationBackends implements TranslationBackends {
  AppTranslationBackends({required this._secrets, required this._onDevice, this._client});

  final SecretsStore _secrets;
  final OnDeviceTranslation _onDevice;
  http.Client? _client;

  /// Created only when an online provider is first used.
  http.Client get _http => _client ??= http.Client();

  static const _openAiModel = 'gpt-4o-mini';
  static const _geminiModel = 'gemini-2.0-flash';

  @override
  Future<String> identityOf(String id) async => switch (id) {
        'openai' => '$id:$_openAiModel',
        'gemini' => '$id:$_geminiModel',
        // Another server may translate differently. The address is hashed.
        'libre' => '$id:${Hashing.hex64((await _secrets.read(SecretKeys.libreUrl))?.trim() ?? '')}',
        _ => id,
      };

  @override
  Future<TranslationProvider> create(String id) async {
    Future<String> need(String key, String what) async {
      final v = await _secrets.read(key);
      if (v == null || v.trim().isEmpty) {
        throw TranslationException('Add your $what in Settings → Translation.', kind: TranslationFailure.notConfigured);
      }
      return v.trim();
    }

    switch (id) {
      case 'mlkit':
        return MlKitProvider(_onDevice);
      case 'mymemory':
        return MyMemoryProvider(_http);
      case 'deepl':
        return DeepLProvider(_http, await need(SecretKeys.deepl, 'DeepL key'));
      case 'google':
        return GoogleProvider(_http, await need(SecretKeys.google, 'Google API key'));
      case 'azure':
        return AzureProvider(
          _http,
          await need(SecretKeys.azure, 'Azure key'),
          (await _secrets.read(SecretKeys.azureRegion))?.trim() ?? '',
        );
      case 'libre':
        return LibreProvider(
          _http,
          await need(SecretKeys.libreUrl, 'LibreTranslate server URL'),
          (await _secrets.read(SecretKeys.libreKey))?.trim(),
        );
      case 'openai':
        return OpenAiProvider(_http, await need(SecretKeys.openAi, 'OpenAI key'), model: _openAiModel);
      case 'gemini':
        return GeminiProvider(_http, await need(SecretKeys.gemini, 'Gemini key'), model: _geminiModel);
      default:
        throw TranslationException('Unknown translation provider "$id".');
    }
  }

  void close() => _client?.close();
}
