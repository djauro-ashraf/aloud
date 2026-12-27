/// Pure-Dart domain logic for Aloud: text segmentation, speech
/// normalisation, listening rules, PDF clean-up and reading models.
///
/// This package has no Flutter or platform dependency, so everything in it
/// can be unit-tested on any machine.
library;

export 'src/audio/mp3_check.dart';
export 'src/audio/wav_codec.dart';
export 'src/library/library_logic.dart';
export 'src/pdf/page_box.dart';
export 'src/pdf/page_coverage.dart';
export 'src/pdf/page_index.dart';
export 'src/pdf/page_index_session.dart';
export 'src/pdf/page_words.dart';
export 'src/pdf/pdf_cleanup.dart';
export 'src/pdf/pdf_placement.dart';
export 'src/pdf/pdf_section_map.dart';
export 'src/pdf/section_placer.dart';
export 'src/reading/block_classifier.dart';
export 'src/reading/reading_model.dart';
export 'src/reading/section_cleanup.dart';
export 'src/rules/rule_engine.dart';
export 'src/rules/rule_model.dart';
export 'src/rules/rule_templates.dart';
export 'src/rules/spoken_word_map.dart';
export 'src/text/code_units.dart';
export 'src/text/hashing.dart';
export 'src/text/number_words.dart';
export 'src/text/paragraphs.dart';
export 'src/text/sentence_splitter.dart';
export 'src/text/text_normalizer.dart';
export 'src/text/word_tokens.dart';
export 'src/translate/batching.dart';
export 'src/translate/language_resolution.dart';
export 'src/translate/languages.dart';
export 'src/translate/model_store.dart';
export 'src/translate/section_translation.dart';
export 'src/translate/translation_cache.dart';
export 'src/translate/translation_exception.dart';
export 'src/translate/translator_pool.dart';
export 'src/tts/sherpa_catalog.dart';
export 'src/tts/speech_failure.dart';
export 'src/tts/ssml.dart';
export 'src/tts/voice.dart';
export 'src/util/cancel_token.dart';
export 'src/util/play_gate.dart';
export 'src/web/web_text_polisher.dart';
