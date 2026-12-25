import 'dart:async';

import 'package:flutter/foundation.dart';

/// Which upstream, model, and (for subscription upstreams) masked account a
/// `generate_image` call is running or ran with.
@immutable
class ImageRunSource {
  const ImageRunSource({
    required this.providerName,
    required this.modelName,
    this.modelRef,
    this.providerId,
    this.modelId,
    this.account,
  });

  final String providerName;
  final String modelName;

  /// `@<providerId>/<modelId>`, when resolved from an upstream.
  final String? modelRef;
  final String? providerId;
  final String? modelId;

  /// Masked subscription account (e.g. `al***th@gmail.com`) when the upstream
  /// signs in with subscription accounts; null for API-key upstreams.
  final String? account;

  /// `Provider · Model`, or `Provider · Model · al***th@gmail.com` for
  /// subscription accounts.
  String get label => [
    providerName,
    modelName,
    if (account case final account? when account.isNotEmpty) account,
  ].join(' · ');

  @override
  bool operator ==(Object other) =>
      other is ImageRunSource &&
      other.providerName == providerName &&
      other.modelName == modelName &&
      other.modelRef == modelRef &&
      other.providerId == providerId &&
      other.modelId == modelId &&
      other.account == account;

  @override
  int get hashCode => Object.hash(
    providerName,
    modelName,
    modelRef,
    providerId,
    modelId,
    account,
  );
}

/// The calls of `generate_image` waiting on the user to pick the image
/// model (no default picked, none named), by their tool use's id: their
/// steps ask (see image_steps.dart). And the model (and masked subscription
/// account, if any) each was made with, once picked or started.
///
/// A step asks from the moment it shows, before its call has come to the
/// app's tools (the agent's message streams in first): what is answered
/// meanwhile is kept, for the call to take as it comes.
class ImagePicks extends ChangeNotifier {
  static final instance = ImagePicks();

  final Map<String, Completer<String?>> _waiting = {};
  final Map<String, String> _picked = {};
  final Set<String> _declined = {};
  final Map<String, ImageRunSource> _runs = {};

  /// Whether call [id] waits on the user.
  bool waiting(String? id) => id != null && _waiting.containsKey(id);

  /// Whether call [id] was answered: picked, or declined.
  bool answered(String? id) =>
      id != null && (_picked.containsKey(id) || _declined.contains(id));

  /// The model (a model ref) call [id] was made with, as picked.
  String? picked(String? id) => id == null ? null : _picked[id];

  /// The resolved upstream, model, and masked subscription account of call
  /// [id], once started or finished.
  ImageRunSource? runOf(String? id) => id == null ? null : _runs[id];

  /// Records the active [source] of call [id] (and updates it if the request
  /// fails over to another subscription account).
  void noteRun(String id, ImageRunSource source) {
    if (_runs[id] == source) return;
    _runs[id] = source;
    notifyListeners();
  }

  /// Waits for the user to pick call [id]'s model: its ref, or null when
  /// they declined, or the call was given up ([cancelled]). At once when
  /// they already answered.
  Future<String?> ask(String id, {Future<void>? cancelled}) {
    if (_picked[id] case final model?) return Future.value(model);
    if (_declined.contains(id)) return Future.value();
    final waiting = _waiting[id] ??= Completer<String?>();
    unawaited(cancelled?.then((_) => _finish(id, null)));
    notifyListeners();
    return waiting.future;
  }

  /// Makes call [id] with [model] (a model ref), now or as it comes.
  void pick(String id, String model) {
    _picked[id] = model;
    if (!_finish(id, model)) notifyListeners();
  }

  /// Gives call [id] up: the user would not make it.
  void decline(String id) {
    _declined.add(id);
    if (!_finish(id, null)) notifyListeners();
  }

  /// Clears recorded picks and run metadata between tests.
  @visibleForTesting
  void clear() {
    for (final waiting in _waiting.values) {
      if (!waiting.isCompleted) waiting.complete(null);
    }
    _waiting.clear();
    _picked.clear();
    _declined.clear();
    _runs.clear();
    notifyListeners();
  }

  /// Answers call [id]'s wait, if it waits.
  bool _finish(String id, String? model) {
    final waiting = _waiting.remove(id);
    if (waiting == null) return false;
    waiting.complete(model);
    notifyListeners();
    return true;
  }
}
