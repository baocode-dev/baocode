import 'dart:typed_data';

import 'composer_files.dart';
import 'paste_store_stub.dart'
    if (dart.library.io) 'paste_store_io.dart'
    as platform;

/// Pastes too long to go in a message as they are: each kept in a file of
/// this machine's app data (`<data>/pastes/`, named by what it holds), and
/// the message saying where, for the agent to read (Claude Code is let read
/// the folder, see [ClaudeLaunch.readable]). Shorter ones go in the message
/// whole; so do all of a remote project's, whose agent cannot read this
/// machine's files. Either way they show as the same tag.
abstract final class PasteStore {
  /// Kept in a file past this many characters…
  static const maxSentLength = 40000;

  /// …or lines.
  static const maxSentLines = 1000;

  /// Whether [text], pasted, goes in a file rather than in the message.
  static bool isStored(String text) =>
      text.length > maxSentLength ||
      hasMoreNewlinesThan(text, maxSentLines - 1);

  /// Where they are kept; null where there are no files (the web).
  static String? get directory => platform.pastesDirectory();

  /// Keeps [text]; where, or null where it could not be.
  static String? save(String text) => platform.savePaste(text);

  /// [save] off the UI thread so multi-megabyte pastes do not stall input.
  static Future<String?> saveAsync(String text) =>
      platform.savePasteAsync(text);

  /// A [PastedText] for [text], kept in a file when [isStored] holds.
  static PastedText make(int number, String text, {bool quoted = false}) {
    if (isStored(text)) {
      if (save(text) case final path?) {
        return PastedText(
          number: number,
          text: '',
          file: path,
          lines: countExtraLines(text),
          quoted: quoted,
        );
      }
    }
    return PastedText(number: number, text: text, quoted: quoted);
  }

  /// Async [make]: hashes and writes [text] off the UI thread when [isStored].
  static Future<PastedText> makeAsync(
    int number,
    String text, {
    bool quoted = false,
  }) async {
    if (isStored(text)) {
      if (await saveAsync(text) case final path?) {
        return PastedText(
          number: number,
          text: '',
          file: path,
          lines: countExtraLines(text),
          quoted: quoted,
        );
      }
    }
    return PastedText(number: number, text: text, quoted: quoted);
  }

  /// Keeps a picture sent, [bytes] as the agent was sent them, in
  /// `images/` beside the pastes (read as they are): for the agent to use
  /// as a file (#1129). Where, or null where it could not be.
  static String? saveImage(Uint8List bytes, String mediaType) =>
      platform.saveImage(bytes, switch (mediaType) {
        'image/jpeg' => 'jpg',
        'image/gif' => 'gif',
        'image/webp' => 'webp',
        _ => 'png',
      });

  /// What the paste kept at [path] says; null where it is gone. One kept
  /// before the app's data moved is looked for where they are now.
  static Future<String?> read(String path) => platform.readPaste(path);

  /// [read], at once: for a copy, which has to have it now.
  static String? readNow(String path) => platform.readPasteNow(path);

  /// An image kept at [path] (see [saveImage]), read at once: null where it
  /// is gone.
  static Uint8List? readImageNow(String path) => platform.readImageNow(path);

  /// [text], a message with its [codeAppendix], with the pastes in it that
  /// are too long ([isStored]) kept in files, and named in their place.
  static String offload(String text) {
    bool stores(AppendedText reference) =>
        reference is PastedText &&
        reference.file == null &&
        isStored(reference.text);
    final (:body, :references) = splitCodeAppendix(text);
    if (!references.values.any(stores)) return text;
    return body +
        codeAppendix([
          for (final reference in references.values)
            if (stores(reference))
              switch (save((reference as PastedText).text)) {
                final path? => reference.storedAt(path),
                null => reference,
              }
            else
              reference,
        ]);
  }

  /// [text], a message with its [codeAppendix], with any pastes kept in local
  /// files read back inline (for a remote project's agent that cannot read
  /// this machine's files).
  static String inline(String text) {
    bool isKept(AppendedText reference) =>
        reference is PastedText && reference.file != null;
    final (:body, :references) = splitCodeAppendix(text);
    if (!references.values.any(isKept)) return text;
    return body +
        codeAppendix([
          for (final reference in references.values)
            if (reference case PastedText(:final file?))
              switch (readNow(file)) {
                final content? => PastedText(
                  number: reference.number,
                  text: content,
                  quoted: reference.quoted,
                ),
                null => reference,
              }
            else
              reference,
        ]);
  }
}
