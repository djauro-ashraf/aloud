import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aloud_core/aloud_core.dart';
import 'package:http/http.dart' as http;

import 'speech_backend.dart';

/// Microsoft's neural voices through the Azure Speech REST API, using the
/// user's own key.
///
/// This is the supported route to these voices. The free endpoint behind
/// Edge's "Read aloud" was never offered to other apps, and since October 2026
/// it rejects them.
///
/// https://learn.microsoft.com/azure/ai-services/speech-service/rest-text-to-speech
final class AzureSpeechClient {
  AzureSpeechClient({
    required String key,
    required String region,
    required this._http,
    this.retry = const RetryPolicy(),
    Future<void> Function(Duration)? wait,
  })  : _key = key.trim(),
        region = region.replaceAll(RegExp(r'\s'), '').toLowerCase(),
        _wait = wait ?? Future<void>.delayed;

  static const outputFormat = 'audio-24khz-48kbitrate-mono-mp3';

  final String _key;
  final String region;

  /// Owned by the caller, who closes it.
  final http.Client _http;
  final RetryPolicy retry;
  final Future<void> Function(Duration) _wait;

  Uri _uri(String path) {
    if (_key.isEmpty || region.isEmpty) {
      throw const SpeechException(
        'Add your Azure Speech key and region under Voice & engine.',
        failure: SpeechFailure.notConfigured,
      );
    }
    // The region becomes part of the host name the key is sent to.
    if (!RegExp(r'^[a-z0-9]+$').hasMatch(region)) {
      throw SpeechException(
        '"$region" is not an Azure region name (for example westeurope).',
        failure: SpeechFailure.notConfigured,
      );
    }
    final domain = region.startsWith('usgov')
        ? 'azure.us'
        : region.startsWith('china')
            ? 'azure.cn'
            : 'microsoft.com';
    return Uri.https('$region.tts.speech.$domain', path);
  }

  Map<String, String> get _auth => {'Ocp-Apim-Subscription-Key': _key, 'User-Agent': 'Aloud'};

  /// Synthesises [text] with [voice]; returns complete MP3 bytes.
  Future<Uint8List> synthesize({required String text, required String voice}) async {
    final uri = _uri('/cognitiveservices/v1');
    final body = utf8.encode(SsmlBuilder.build(text: text, voice: voice));
    final timeout = Duration(seconds: (8 + text.length / 40).clamp(8, 30).round());
    for (var attempt = 1;; attempt++) {
      try {
        return await _post(uri, body, voice, timeout);
      } on SpeechException catch (e) {
        final delay = retry.delayAfter(attempt, e.failure, retryAfter: e.retryAfter);
        if (delay == null) rethrow;
        await _wait(delay);
      }
    }
  }

  Future<Uint8List> _post(Uri uri, List<int> body, String voice, Duration timeout) async {
    final res = await _guard(
      () => _http.post(
        uri,
        headers: {..._auth, 'Content-Type': 'application/ssml+xml', 'X-Microsoft-OutputFormat': outputFormat},
        body: body,
      ),
      timeout,
    );
    if (res.statusCode == 400 && await _isMissing(voice)) {
      throw SpeechException(
        'The voice $voice is not available in the region $region. Choose another voice.',
        failure: SpeechFailure.voiceUnavailable,
      );
    }
    _check(res);
    final declared = res.contentLength;
    final audio = res.bodyBytes;
    if ((declared != null && declared != audio.length) || !Mp3Check.isComplete(audio)) {
      throw const SpeechException('Azure Speech sent incomplete audio.', failure: SpeechFailure.incompleteAudio);
    }
    return audio;
  }

  /// Runs a request, turning transport errors into [SpeechException]s. A
  /// connection dropped mid-response surfaces here as a ClientException.
  Future<http.Response> _guard(Future<http.Response> Function() call, Duration timeout) async {
    const unreachable = SpeechException(
      'Could not reach Azure Speech. Check your connection and region.',
      failure: SpeechFailure.network,
    );
    try {
      return await call().timeout(timeout);
    } on TimeoutException {
      throw const SpeechException('Azure Speech did not answer in time.', failure: SpeechFailure.timeout);
    } on http.ClientException {
      throw unreachable;
    } on IOException {
      throw unreachable;
    }
  }

  void _check(http.Response res) {
    final code = res.statusCode;
    if (code == 200) return;
    final (failure, message) = switch (code) {
      401 || 403 => (
          SpeechFailure.auth,
          'Azure rejected the Speech key (HTTP $code). Check that the key and region belong to the same resource.'
        ),
      429 => (SpeechFailure.rateLimit, 'Azure Speech rate limit or monthly quota reached.'),
      404 => (SpeechFailure.notConfigured, 'There is no Azure Speech service for the region $region.'),
      400 || 415 => (SpeechFailure.badRequest, 'Azure Speech rejected the request (HTTP $code).'),
      >= 500 => (SpeechFailure.service, 'Azure Speech is having trouble (HTTP $code).'),
      _ => (SpeechFailure.other, 'Azure Speech error (HTTP $code).'),
    };
    final seconds = int.tryParse(res.headers['retry-after'] ?? '');
    throw SpeechException(message, failure: failure, retryAfter: seconds == null ? null : Duration(seconds: seconds));
  }

  Future<bool> _isMissing(String voice) async {
    try {
      final voices = await fetchVoices();
      return voices.isNotEmpty && !voices.any((v) => v.id == voice);
    } on SpeechException {
      return false; // Can't tell; report the original error.
    }
  }

  /// The voices offered in this region.
  Future<List<VoiceInfo>> fetchVoices() async {
    final uri = _uri('/cognitiveservices/voices/list');
    final res = await _guard(() => _http.get(uri, headers: _auth), const Duration(seconds: 15));
    _check(res);
    try {
      final list = jsonDecode(utf8.decode(res.bodyBytes)) as List<Object?>;
      return [
        for (final v in list.cast<Map<String, Object?>>())
          VoiceInfo(
            engine: EngineKind.edge,
            id: v['ShortName']! as String,
            name: NeuralVoiceCatalog.friendlyName(v['ShortName']! as String),
            locale: v['Locale']! as String,
            gender: v['Gender'] as String?,
          ),
      ]..sort((a, b) => a.locale.compareTo(b.locale));
    } on Object {
      throw const SpeechException('Azure Speech sent an unreadable voice list.', failure: SpeechFailure.service);
    }
  }
}

/// Azure Speech as a [ClipSynthesizer].
final class AzureSynthesizer implements ClipSynthesizer {
  AzureSynthesizer(this._client);

  final AzureSpeechClient _client;

  @override
  String get extension => 'mp3';

  // Same voices as before, so clips cached by earlier versions stay valid.
  @override
  String get variant => '';

  @override
  Future<Uint8List> synthesize(String text, VoiceInfo voice) => _client.synthesize(text: text, voice: voice.id);
}

/// Built-in voice list, used when the live list can't be fetched.
abstract final class NeuralVoiceCatalog {
  /// `en-US-AriaNeural` → `Aria`.
  static String friendlyName(String shortName) {
    final parts = shortName.split('-');
    return parts.length >= 3 ? parts.sublist(2).join('-').replaceAll('Neural', '') : shortName;
  }

  static VoiceInfo _v(String id, String gender) => VoiceInfo(
        engine: EngineKind.edge,
        id: id,
        name: friendlyName(id),
        locale: id.split('-').take(2).join('-'),
        gender: gender,
      );

  static final List<VoiceInfo> voices = [
    _v('en-US-AriaNeural', 'Female'), _v('en-US-JennyNeural', 'Female'),
    _v('en-US-AvaNeural', 'Female'), _v('en-US-EmmaNeural', 'Female'),
    _v('en-US-MichelleNeural', 'Female'), _v('en-US-AndrewNeural', 'Male'),
    _v('en-US-BrianNeural', 'Male'), _v('en-US-GuyNeural', 'Male'),
    _v('en-US-ChristopherNeural', 'Male'), _v('en-US-EricNeural', 'Male'),
    _v('en-US-RogerNeural', 'Male'), _v('en-US-SteffanNeural', 'Male'),
    _v('en-GB-SoniaNeural', 'Female'), _v('en-GB-LibbyNeural', 'Female'),
    _v('en-GB-RyanNeural', 'Male'), _v('en-GB-ThomasNeural', 'Male'),
    _v('en-AU-NatashaNeural', 'Female'), _v('en-AU-WilliamNeural', 'Male'),
    _v('en-IN-NeerjaNeural', 'Female'), _v('en-IN-PrabhatNeural', 'Male'),
    _v('es-ES-ElviraNeural', 'Female'), _v('es-ES-AlvaroNeural', 'Male'),
    _v('es-MX-DaliaNeural', 'Female'), _v('es-MX-JorgeNeural', 'Male'),
    _v('fr-FR-DeniseNeural', 'Female'), _v('fr-FR-HenriNeural', 'Male'),
    _v('de-DE-KatjaNeural', 'Female'), _v('de-DE-ConradNeural', 'Male'),
    _v('it-IT-ElsaNeural', 'Female'), _v('it-IT-DiegoNeural', 'Male'),
    _v('pt-BR-FranciscaNeural', 'Female'), _v('pt-BR-AntonioNeural', 'Male'),
    _v('pt-PT-RaquelNeural', 'Female'), _v('ru-RU-SvetlanaNeural', 'Female'),
    _v('ru-RU-DmitryNeural', 'Male'), _v('ja-JP-NanamiNeural', 'Female'),
    _v('ja-JP-KeitaNeural', 'Male'), _v('ko-KR-SunHiNeural', 'Female'),
    _v('ko-KR-InJoonNeural', 'Male'), _v('zh-CN-XiaoxiaoNeural', 'Female'),
    _v('zh-CN-YunxiNeural', 'Male'), _v('zh-CN-YunjianNeural', 'Male'),
    _v('zh-TW-HsiaoChenNeural', 'Female'), _v('ar-SA-ZariyahNeural', 'Female'),
    _v('hi-IN-SwaraNeural', 'Female'), _v('hi-IN-MadhurNeural', 'Male'),
    _v('tr-TR-EmelNeural', 'Female'), _v('nl-NL-ColetteNeural', 'Female'),
    _v('pl-PL-ZofiaNeural', 'Female'), _v('id-ID-GadisNeural', 'Female'),
    _v('vi-VN-HoaiMyNeural', 'Female'), _v('th-TH-PremwadeeNeural', 'Female'),
    _v('uk-UA-PolinaNeural', 'Female'),
  ];

  /// A sensible voice for a language code (`es`, `ja`, …), if one exists.
  static VoiceInfo? defaultFor(String language) {
    final l = language.split(RegExp('[-_]')).first.toLowerCase();
    return voices.where((v) => v.language == l).firstOrNull;
  }

  static VoiceInfo? byId(String id) => voices.where((v) => v.id == id).firstOrNull;
}
