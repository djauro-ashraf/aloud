import 'dart:async';

import 'package:aloud_core/aloud_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/core_providers.dart';
import '../../core/prefs.dart';
import '../../core/ui/widgets.dart';
import '../../data/repositories/settings_repository.dart';
import 'mlkit_translation.dart';
import 'translation_factory.dart';

/// Choose the target language and provider, and store API keys securely.
class TranslationSettingsPage extends ConsumerStatefulWidget {
  const TranslationSettingsPage({super.key});

  @override
  ConsumerState<TranslationSettingsPage> createState() => _TranslationSettingsPageState();
}

class _TranslationSettingsPageState extends ConsumerState<TranslationSettingsPage> {
  final _controllers = <String, TextEditingController>{};

  TextEditingController _controllerFor(String key) {
    return _controllers.putIfAbsent(key, () {
      final c = TextEditingController();
      ref.read(servicesProvider).secrets.read(key).then((v) {
        if (mounted && v != null) c.text = v;
      });
      return c;
    });
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final target = ref.pref(Prefs.translateTarget);
    final providerId = ref.pref(Prefs.translateProvider);
    final info = TranslationProviders.info(providerId);
    final secrets = ref.read(servicesProvider).secrets;

    return Scaffold(
      appBar: AppBar(title: const Text('Translation')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const SectionLabel('Translate into'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: DropdownButtonFormField<String>(
              initialValue: Languages.all.any((l) => l.code == target) ? target : 'en',
              items: [for (final l in Languages.all) DropdownMenuItem(value: l.code, child: Text(l.name))],
              onChanged: (v) => ref.setPref(Prefs.translateTarget, v ?? 'en'),
            ),
          ),
          const SectionLabel('Provider'),
          for (final p in TranslationProviders.infos)
            ListTile(
              selected: p.id == providerId,
              leading: Icon(p.id == providerId ? Icons.check_circle : Icons.radio_button_unchecked),
              title: Text(p.label),
              subtitle: Text(p.blurb),
              onTap: () => ref.setPref(Prefs.translateProvider, p.id),
            ),
          if (info.secrets.isNotEmpty) ...[
            const SectionLabel('Credentials'),
            for (final (key, label) in info.secrets)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: TextField(
                  controller: _controllerFor(key),
                  obscureText: key != SecretKeys.libreUrl && key != SecretKeys.azureRegion,
                  decoration: InputDecoration(
                    labelText: label,
                    helperText: 'Stored in the Android Keystore on this device only.',
                  ),
                  onChanged: (v) => secrets.write(key, v.trim()),
                ),
              ),
          ],
          if (info.id == 'mlkit') ...[
            const SectionLabel('On-device models'),
            _ModelList(target: target),
          ],
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Translations are saved per chapter, so a chapter is translated only once. '
              'Cloud providers receive the text you translate.',
            ),
          ),
        ],
      ),
    );
  }
}

/// Installed language models, with download, retry and delete.
class _ModelList extends ConsumerStatefulWidget {
  const _ModelList({required this.target});

  final String target;

  @override
  ConsumerState<_ModelList> createState() => _ModelListState();
}

class _ModelListState extends ConsumerState<_ModelList> {
  late final OnDeviceTranslation _engine = ref.read(onDeviceTranslationProvider);
  StreamSubscription<String>? _changes;
  String? _unavailable;

  @override
  void initState() {
    super.initState();
    _changes = _engine.models.changes.listen((_) {
      if (mounted) setState(() {});
    });
    unawaited(_check());
  }

  @override
  void didUpdateWidget(_ModelList old) {
    super.didUpdateWidget(old);
    if (old.target != widget.target) unawaited(_check());
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  /// ML Kit cannot list installed models, so ask about each offered language.
  Future<void> _check() async {
    try {
      for (final language in {widget.target, for (final l in Languages.all) l.code}) {
        await _engine.models.isDownloaded(language);
        if (!mounted) return;
      }
      setState(() {});
    } on TranslationException catch (e) {
      if (mounted) setState(() => _unavailable = e.message);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on TranslationException catch (e) {
      if (mounted) context.snack(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final unavailable = _unavailable;
    if (unavailable != null) return ListTile(leading: const Icon(Icons.error_outline), title: Text(unavailable));
    // The target first, then whatever else is installed or in progress.
    final shown = [
      widget.target,
      for (final l in Languages.all)
        if (l.code != widget.target && _engine.models.statusOf(l.code).state != ModelState.notDownloaded) l.code,
    ];
    return Column(
      children: [
        for (final language in shown) _tile(language),
        const ListTile(dense: true, title: Text('Source-language models download automatically when first needed.')),
      ],
    );
  }

  Widget _tile(String language) {
    final status = _engine.models.statusOf(language);
    final (subtitle, trailing) = switch (status.state) {
      ModelState.downloading => (
          'Downloading…',
          const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)) as Widget,
        ),
      // English is built into ML Kit and cannot be removed.
      ModelState.downloaded => (
          'Downloaded',
          language == 'en'
              ? const Icon(Icons.check)
              : IconButton(
                  tooltip: 'Delete',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => unawaited(_run(() => _engine.deleteModel(language))),
                ),
        ),
      ModelState.failed => (
          status.error ?? 'Download failed',
          FilledButton.tonal(
            onPressed: () => unawaited(_run(() => _engine.models.ensure(language))),
            child: const Text('Retry'),
          ),
        ),
      ModelState.notDownloaded => (
          'Not downloaded',
          FilledButton.tonal(
            onPressed: () => unawaited(_run(() => _engine.models.ensure(language))),
            child: const Text('Download'),
          ),
        ),
    };
    return ListTile(
      leading: const Icon(Icons.download_for_offline_outlined),
      title: Text(Languages.nameOf(language)),
      subtitle: Text(subtitle),
      trailing: trailing,
    );
  }
}
