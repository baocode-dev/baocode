import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../chat/chat_models.dart';
import '../chat/composer/composer_picker.dart';
import '../chat/selection/chat_selection.dart';
import '../chat/widgets/content_image.dart';
import '../chat/widgets/copy_button.dart';
import '../chat/widgets/hover_builder.dart';
import '../chat/widgets/step_header.dart';
import '../chat/widgets/tool_call_row.dart' show toolVerb;
import '../ide/ide_button.dart';
import '../ide/ide_hover.dart';
import '../kernel/kernel_types.dart';
import '../l10n/l10n.dart';
import '../models/codex/codex_service.dart';
import '../models/image_api.dart';
import '../models/model_icons.dart';
import '../models/model_provider.dart';
import '../models/model_providers.dart';
import '../models/model_runtime.dart' show codexService;
import '../theme/app_theme.dart';
import 'image_picks.dart';
import 'image_tools.dart';

/// A picture's icon (Remix Icon's image-line), an image step's.
const imageIcon = 'assets/icons/image-line.svg';

typedef RetryImage = Future<ImageGeneration> Function(
  Map<String, Object?> input, {
  required ImageSession session,
  required String ref,
});

/// A call of `generate_image` (see image_tools.dart) as a step: its line,
/// which upstream and model (and masked subscription account, if any) make
/// them, then the pictures it made, whole, as the conversation's answer
/// would show them. While no image model is the default, it first asks which
/// to make them with ([ImagePicks]); while they are made, their places, as
/// big as they will be, a light sweeping across. The provider icon shows
/// the source on hover and opens the default image picker on click. A faint
/// button copies the prompt. The step opens to what it answered (where
/// they were saved, or why it failed).
class ImageStep extends StatefulWidget {
  const ImageStep({
    super.key,
    required this.item,
    this.expanded = false,
    this.onToggle,
    this.accounts,
    this.session,
    this.generate = ImageTools.retry,
  });

  /// A retry runs in the original session only, never the active project.
  final ImageSession? session;
  final RetryImage generate;
  final ToolCallItem item;
  final bool expanded;
  final VoidCallback? onToggle;

  /// Override for subscription account state under test; defaults to
  /// [codexService].
  final CodexService? accounts;

  @override
  State<ImageStep> createState() => _ImageStepState();
}

class _ImageStepState extends State<ImageStep> {
  /// Made the default from this step: it says so.
  bool _madeDefault = false;

  /// Whether the mouse is over it: its prompt's copy button shows. Not a
  /// rebuild of it all, which would lose a selection in its line.
  final _hovered = ValueNotifier(false);

  ToolCallItem get item => widget.item;

  CodexService get _accounts => widget.accounts ?? codexService;

  _ImageRetry? get _retry {
    if (item.status != ToolStatus.failed || widget.session == null) return null;
    if (item.input['prompt'] case final String prompt
        when prompt.trim().isNotEmpty) {
      final refs = item.input['reference_images'];
      if ((refs == null || refs is List) &&
          ImageHost(widget.session!.cwd).hasWorkspace) {
        return _ImageRetry.of(item);
      }
    }
    return null;
  }

  @override
  void dispose() {
    _hovered.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => _hovered.value = true,
    onExit: (_) => _hovered.value = false,
    child: ListenableBuilder(
      listenable: Listenable.merge([
        ImagePicks.instance,
        ModelProviders.current,
        _accounts,
        _retry,
      ]),
      builder: (context, _) => _build(context),
    ),
  );

  Widget _build(BuildContext context) {
    final l10n = context.l10n;
    final providers = ModelProviders.current;
    final accounts = _accounts;
    final running = item.status == ToolStatus.running;
    final picks = ImagePicks.instance;
    // Its input comes whole with the agent's message, after its line
    // shows: until then, what it will ask is not known, nor its shape.
    final known = callInputKnown(item);
    final asking = running && known && asksForModel(item, providers);
    // Declined before its call came: it fails as it does.
    final declined =
        picks.answered(item.callId) && picks.picked(item.callId) == null;
    final output = item.output?.trimRight() ?? '';
    final images = toolImages(item);
    final fileImages = images.isEmpty && item.status != ToolStatus.failed
        ? item.imageFiles
        : const <String>[];
    final used = imageModelUsed(item);
    final retry = declined ? null : _retry;
    final retrying = retry?.running != null;
    final retried = retry?.madeWith != null;
    final canRetry =
        retry != null &&
        !retrying &&
        !retried &&
        providers.imageModels.isNotEmpty;
    final source =
        retry?.madeWith ??
        retry?.running ??
        imageSourceOf(item, providers, accounts: accounts);
    final details = [
      if (output.isNotEmpty) output,
      ?retry?.error,
      if (retry != null)
        for (final image in retry.images) image.file!,
    ];
    final Widget? action;
    if (used == null ||
        item.status == ToolStatus.failed ||
        item.status == ToolStatus.denied ||
        providers.imageModels.every(
          (entry) => modelRef(entry.provider.id, entry.model.id) != used,
        )) {
      action = null;
    } else if (providers.imageModel == null) {
      action = _DefaultButton(
        onTap: () {
          setState(() => _madeDefault = true);
          unawaited(providers.setImageModel(used));
        },
      );
    } else if (_madeDefault && used == providers.imageModel) {
      action = Text(
        l10n.imageDefaultSet,
        style: TextStyle(color: AppColors.textFaint, fontSize: 12),
      );
    } else {
      action = null;
    }
    final prompt = switch (item.input['prompt']) {
      final String text when text.trim().isNotEmpty => text.trim(),
      _ => null,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        StepHeader(
          verb: retrying
              ? l10n.toolGeneratingImage
              : retried
              ? l10n.toolGeneratedImage
              : item.label ??
                    (asking
                        ? l10n.toolImageWaiting
                        : toolVerb(item.kind, status: item.status, l10n: l10n)),
          object: item.target,
          running: retrying || (running && !asking),
          expanded: widget.expanded,
          onToggle: details.isEmpty ? null : widget.onToggle,
          icon: SvgPicture.asset(
            imageIcon,
            width: 14,
            height: 14,
            colorFilter: ColorFilter.mode(AppColors.textMuted, BlendMode.srcIn),
          ),
          action: source == null && (prompt == null || asking)
              ? action
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (action != null) ...[action, const SizedBox(width: 4)],
                    _HoverActions(
                      hovered: _hovered,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (canRetry)
                            _ImageRetryActions(
                              item: item,
                              retry: retry,
                              session: widget.session!,
                              accounts: accounts,
                              generate: widget.generate,
                            )
                          else if (source != null)
                            _ImageSourceButton(
                              source: source,
                              accounts: accounts,
                            ),
                          if (prompt != null && !asking)
                            ChatUnselectable(
                              child: CopyButton(
                                text: prompt,
                                tooltip: l10n.imageCopyPrompt,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
        if (widget.expanded && details.isNotEmpty)
          StepBody(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final detail in details) Text(detail, style: stepMono),
              ],
            ),
          ),
        if (retried)
          ToolImages(images: retry!.images)
        else if (asking)
          _PickCard(
            callId: item.callId!,
            models: providers.imageModels,
            accounts: accounts,
          )
        else if (running && known && !declined)
          _Making(count: imageCount(item.input), aspectRatio: _aspectRatio())
        else if (images.isNotEmpty)
          ToolImages(images: images)
        else if (fileImages.isNotEmpty)
          ToolFileImages(files: fileImages, aspectRatio: _aspectRatio()),
      ],
    );
  }

  /// The shape the pictures will have: of the size asked of the model.
  double _aspectRatio() {
    final input = item.input;
    final ref =
        ImagePicks.instance.runOf(item.callId)?.modelRef ??
        ImagePicks.instance.picked(item.callId) ??
        switch ((input['model'], ModelProviders.current.imageModels)) {
          (final String ref, _) => ref,
          (_, [(:final provider, :final model), ...]) => modelRef(
            provider.id,
            model.id,
          ),
          _ => null,
        };
    final model = parseModelRef(ref)?.model ?? ref;
    final size = imageSizeFor(
      model ?? '',
      ImageRequest(
        prompt: '',
        size: switch (input['size']) {
          final String size => size,
          _ => null,
        },
        aspectRatio: switch (input['aspect_ratio']) {
          final String aspect => aspect,
          _ => null,
        },
      ),
    );
    return switch (parseImageSize(size)) {
      (:final width, :final height) => width / height,
      null => 1,
    };
  }
}

/// Whether [item]'s input has come: the streamed start of its call has
/// none, the agent's whole message all of it (its prompt among it).
bool callInputKnown(ToolCallItem item) => item.input.containsKey('prompt');

/// Whether [item], a call under way, asks the user for its model: it
/// names none, and no default is picked ([ImageTools]'s choice). From the
/// moment its input is known, not once its call has come to the tool (the
/// agent's message comes first), until answered.
bool asksForModel(ToolCallItem item, ModelProviders providers) {
  final picks = ImagePicks.instance;
  final id = item.callId;
  if (id == null || picks.answered(id) || picks.runOf(id) != null) return false;
  if (picks.waiting(id)) return true;
  if (item.input['model'] case final String named when named.isNotEmpty) {
    return false;
  }
  final models = providers.imageModels;
  if (models.isEmpty) return false;
  final picked = providers.imageModel;
  return !models.any(
    (entry) => modelRef(entry.provider.id, entry.model.id) == picked,
  );
}

/// The image model (a model ref) [item] was made with: as recorded or picked
/// in its step, else as its answer says; null while not known.
String? imageModelUsed(ToolCallItem item) =>
    ImagePicks.instance.runOf(item.callId)?.modelRef ??
    ImagePicks.instance.picked(item.callId) ??
    _usedModel.firstMatch(item.output ?? '')?[1];

/// The model ref in the tool's answer's first line ([describeSaved]).
final _usedModel = RegExp(r'^Generated .*? with .*\((@[^()\s]+/[^()\s]+)\)');
final _savedHeader = RegExp(
  r'^Generated (?:an image|\d+ images) with (.+?), saved to:$',
);
final _failedHeader = RegExp(r'^(.+?) failed: ');
final _withModelRef = RegExp(r'^(.*?)\s*\((@[^()\s]+/[^()\s]+)\)$');

/// The upstream, model, and masked subscription account [item] is being
/// made (or was made) with; null before its input has arrived, while the
/// step is still asking the user to pick a model, or when none is known.
ImageRunSource? imageSourceOf(
  ToolCallItem item,
  ModelProviders providers, {
  CodexService? accounts,
}) {
  final running = item.status == ToolStatus.running;
  final known = callInputKnown(item);
  if (running && !known) return null;
  if (running && known && asksForModel(item, providers)) return null;
  final picks = ImagePicks.instance;
  if (picks.answered(item.callId) && picks.picked(item.callId) == null) {
    return null;
  }
  if (picks.runOf(item.callId) case final recorded?) {
    return recorded;
  }
  if (_parseOutputSource(item.output, providers) case final fromOutput?) {
    return fromOutput;
  }
  String? stringInput(String key) => switch (item.input[key]) {
    final String value when value.trim().isNotEmpty => value.trim(),
    _ => null,
  };
  final explicitRef = picks.picked(item.callId) ?? stringInput('model');
  if (explicitRef != null) {
    if (_resolveModelSource(
          explicitRef,
          providers,
          accounts: accounts,
          includeAccount: running,
        )
        case final resolved?) {
      return resolved;
    }
  }
  if (!running) return null;
  if (providers.imageModel case final defaultRef?) {
    if (_resolveModelSource(defaultRef, providers, accounts: accounts)
        case final resolved?) {
      return resolved;
    }
  }
  if (providers.imageModels.firstOrNull case (:final provider, :final model)) {
    return _sourceFor(provider, model, accounts: accounts);
  }
  return null;
}

ImageRunSource _sourceFor(
  ModelProvider provider,
  ProviderModel model, {
  CodexService? accounts,
  String? session,
  bool includeAccount = true,
}) => ImageRunSource(
  providerName: provider.name,
  modelName: model.displayName,
  modelRef: modelRef(provider.id, model.id),
  providerId: provider.id,
  modelId: model.id,
  account: includeAccount
      ? maskedImageAccountFor(
          provider,
          model,
          accounts: accounts,
          session: session,
        )
      : null,
);

ImageRunSource? _resolveModelSource(
  String ref,
  ModelProviders providers, {
  CodexService? accounts,
  bool includeAccount = true,
}) {
  for (final (:provider, :model) in providers.imageModels) {
    if (modelRef(provider.id, model.id) == ref) {
      return _sourceFor(
        provider,
        model,
        accounts: accounts,
        includeAccount: includeAccount,
      );
    }
  }
  if (parseModelRef(ref) case (:final provider, :final model)) {
    if (providers.provider(provider) case final foundProvider?) {
      final foundModel = foundProvider.model(model) ?? ProviderModel(id: model);
      return _sourceFor(
        foundProvider,
        foundModel,
        accounts: accounts,
        includeAccount: includeAccount,
      );
    }
    return null;
  }
  final same = [
    for (final entry in providers.imageModels)
      if (entry.model.id == ref) entry,
  ];
  if (same.length == 1) {
    return _sourceFor(
      same.single.provider,
      same.single.model,
      accounts: accounts,
      includeAccount: includeAccount,
    );
  }
  return null;
}

ImageRunSource? _parseOutputSource(String? output, ModelProviders providers) {
  if (output == null || output.isEmpty) return null;
  final firstLine = output.split('\n').first.trim();
  final raw =
      _savedHeader.firstMatch(firstLine)?.group(1) ??
      _failedHeader.firstMatch(firstLine)?.group(1);
  if (raw == null) return null;
  final withRef = _withModelRef.firstMatch(raw);
  if (withRef == null) return null;
  final label = withRef.group(1)!.trim();
  final ref = withRef.group(2)!;
  final parsed = parseModelRef(ref);
  if (parsed == null) return null;
  final provider = providers.provider(parsed.provider);
  final model = provider?.model(parsed.model);

  if (provider != null && label.startsWith('${provider.name} · ')) {
    final rest = label.substring(provider.name.length + 3).trim();
    if (model != null && rest == model.displayName) {
      return ImageRunSource(
        providerName: provider.name,
        modelName: model.displayName,
        modelRef: ref,
        providerId: parsed.provider,
        modelId: parsed.model,
      );
    }
    if (model != null && rest.startsWith('${model.displayName} · ')) {
      final account = maskSubscriptionAccount(
        rest.substring(model.displayName.length + 3),
      );
      return ImageRunSource(
        providerName: provider.name,
        modelName: model.displayName,
        modelRef: ref,
        providerId: parsed.provider,
        modelId: parsed.model,
        account: account.isEmpty ? null : account,
      );
    }
  }

  final parts = label
      .split(' · ')
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  if (parts.length >= 3) {
    final account = maskSubscriptionAccount(parts.last);
    return ImageRunSource(
      providerName: parts.first,
      modelName: parts.sublist(1, parts.length - 1).join(' · '),
      modelRef: ref,
      providerId: parsed.provider,
      modelId: parsed.model,
      account: account.isEmpty ? null : account,
    );
  }
  if (parts.length == 2) {
    return ImageRunSource(
      providerName: parts.first,
      modelName: parts.last,
      modelRef: ref,
      providerId: parsed.provider,
      modelId: parsed.model,
    );
  }
  if (provider != null) {
    return ImageRunSource(
      providerName: provider.name,
      modelName:
          model?.displayName ?? (parts.isEmpty ? parsed.model : parts.first),
      modelRef: ref,
      providerId: parsed.provider,
      modelId: parsed.model,
    );
  }
  return null;
}

/// How many pictures a call asks for.
int imageCount(Map<String, Object?> input) => switch (input['count']) {
  final num count => count.toInt().clamp(1, 4),
  _ => 1,
};

/// The image models [models] as the model picker lists them: under their
/// upstreams, each with its maker's logo.
List<KernelOption> imageModelOptions(List<ImageModel> models) => [
  for (final (:provider, :model) in models)
    KernelOption(
      modelRef(provider.id, model.id),
      model.displayName,
      Icons.image_outlined,
      model.id,
      group: KernelOptionGroup(
        provider.id,
        provider.name,
        iconBuilder: (size, color) =>
            ProviderIcon(provider.id, size: size, color: color),
      ),
      iconBuilder: (size, color) => ModelIcon(
        provider: provider.id,
        model: model.id,
        size: size,
        color: color,
      ),
    ),
];

Map<String, String> _pickerAccounts(
  List<ImageModel> models,
  CodexService accounts, {
  String? session,
}) {
  final labels = <String, String>{};
  for (final (:provider, :model) in models) {
    if (!provider.protocol.usesAccounts || labels.containsKey(provider.id)) {
      continue;
    }
    if (maskedImageAccountFor(
          provider,
          model,
          accounts: accounts,
          session: session,
        )
        case final masked?) {
      labels[provider.id] = masked;
    }
  }
  return labels;
}

Widget _sourceIcon(String? providerId, bool active) => Container(
  width: 22,
  height: 22,
  alignment: Alignment.center,
  decoration: BoxDecoration(
    color: active ? AppColors.hover : null,
    borderRadius: BorderRadius.circular(5),
  ),
  child: ProviderIcon(
    providerId ?? '',
    size: 14,
    color: active ? AppColors.text : AppColors.textMuted,
  ),
);

/// The icon and hover describe this run. The menu changes the default for
/// future calls; it must not relabel or resubmit this one.
class _ImageSourceButton extends StatelessWidget {
  const _ImageSourceButton({required this.source, required this.accounts});

  final ImageRunSource source;
  final CodexService accounts;

  @override
  Widget build(BuildContext context) {
    final providers = ModelProviders.current;
    final models = providers.imageModels;
    final l10n = context.l10n;
    Widget icon(bool active) => _sourceIcon(source.providerId, active);
    if (models.isEmpty) {
      return IdeHover(message: source.label, child: icon(false));
    }
    final options = imageModelOptions(models);
    final ask = KernelOption('', l10n.modelsImageFirst, Icons.help_outline, '');
    return ChatUnselectable(
      child: _imagePicker(
        context,
        models: models,
        accounts: accounts,
        options: [...options, ask],
        selected:
            options
                .where((option) => option.id == providers.imageModel)
                .firstOrNull ??
            ask,
        title: '${l10n.modelsImage} · ${l10n.imageSetDefault}',
        label: source.label,
        iconProvider: source.providerId,
        onSelected: (option) => unawaited(
          providers.setImageModel(option.id.isEmpty ? null : option.id),
        ),
      ),
    );
  }
}

ComposerPicker _imagePicker(
  BuildContext context, {
  required List<ImageModel> models,
  required CodexService accounts,
  required List<KernelOption> options,
  required KernelOption selected,
  required String label,
  required ValueChanged<KernelOption> onSelected,
  String? session,
  String? title,
  String? iconProvider,
}) {
  final labels = _pickerAccounts(models, accounts, session: session);
  return ComposerPicker(
    options: options,
    selected: selected,
    label: label,
    tooltip: label,
    title: title,
    triggerBuilder: title == null
        ? null
        : (_, hovered, open) => _sourceIcon(iconProvider, hovered || open),
    describes: false,
    alwaysShowGroups: true,
    groupTrailingOf: (group) => labels[group.id],
    menuWidth: labels.isEmpty ? 260 : 300,
    searchPlaceholder: context.l10n.modelsSearch,
    onSelected: onSelected,
  );
}

/// Kept with the failed item while it is in the transcript, even when the
/// history scrolls its row out of view. Never modifies the agent's result.
class _ImageRetry extends ChangeNotifier {
  static final _attempts = Expando<_ImageRetry>();
  static _ImageRetry of(ToolCallItem item) => _attempts[item] ??= _ImageRetry();

  String? picked;
  ImageRunSource? running;
  String? error;
  ImageRunSource? madeWith;
  List<ChatImage> images = const [];

  void pick(KernelOption option) {
    picked = option.id;
    notifyListeners();
  }

  Future<void> run(
    ToolCallItem item,
    ImageSession session,
    ImageRunSource target,
    RetryImage generate,
  ) async {
    if (running != null || madeWith != null) return;
    running = target;
    picked = target.modelRef;
    error = null;
    notifyListeners();
    try {
      final result = await generate(
        item.input,
        session: session,
        ref: target.modelRef!,
      );
      images = [
        for (final image in result.saved)
          (
            image: ImageAttachment(
              bytes: base64Decode(image.preview),
              mediaType: image.previewType,
            ),
            file: image.path,
          ),
      ];
      madeWith = result.source;
    } on Object catch (e) {
      error = e.toString();
    } finally {
      running = null;
      notifyListeners();
    }
  }
}

class _ImageRetryActions extends StatelessWidget {
  const _ImageRetryActions({
    required this.retry,
    required this.item,
    required this.session,
    required this.accounts,
    required this.generate,
  });

  final ToolCallItem item;
  final ImageSession session;
  final CodexService accounts;
  final RetryImage generate;

  final _ImageRetry retry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final providers = ModelProviders.current;
    final models = providers.imageModels;
    if (models.isEmpty) return const SizedBox.shrink();
    // Only an exact ref can preselect a target. A missing or removed source
    // requires a new choice, even if another upstream has the same model.
    final ref =
        retry.picked ??
        imageModelUsed(item) ??
        _parseOutputSource(item.output, providers)?.modelRef ??
        item.input['model'];
    final options = imageModelOptions(models);
    final index = options.indexWhere((option) => option.id == ref);
    final target = index < 0
        ? null
        : _sourceFor(
            models[index].provider,
            models[index].model,
            accounts: accounts,
            session: session.sessionId,
          );
    final references = ImageTools.referencePaths(item.input);
    final tooltip = [
      ?retry.error,
      if (target == null)
        l10n.imagePickTitle
      else
        '${l10n.modelsRetry} · ${target.label}',
      if (target != null && references.isNotEmpty) ...[
        l10n.imageRetryReferences(target.providerName),
        ...references,
      ],
    ].join('\n');
    return ChatUnselectable(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _imagePicker(
            context,
            models: models,
            accounts: accounts,
            session: session.sessionId,
            options: options,
            selected: index < 0
                ? KernelOption(
                    '',
                    l10n.imagePickTitle,
                    Icons.image_outlined,
                    '',
                  )
                : options[index],
            title: l10n.modelsImage,
            label: target?.label ?? l10n.imagePickTitle,
            iconProvider: target?.providerId,
            onSelected: retry.pick,
          ),
          IdeActionButton(
            icon: Icons.refresh_rounded,
            tooltip: tooltip,
            color: target == null ? AppColors.textFaint : AppColors.textMuted,
            onPressed: target == null
                ? null
                : () => retry.run(item, session, target, generate),
          ),
        ],
      ),
    );
  }
}

/// Asks which image model to make the pictures of call [callId] with: the
/// model picker's dropdown, then Generate (or not).
class _PickCard extends StatefulWidget {
  const _PickCard({
    required this.callId,
    required this.models,
    required this.accounts,
  });

  final String callId;
  final List<ImageModel> models;
  final CodexService accounts;

  @override
  State<_PickCard> createState() => _PickCardState();
}

class _PickCardState extends State<_PickCard> {
  String? _picked;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final options = imageModelOptions(widget.models);
    if (options.isEmpty) return const SizedBox.shrink();
    final selected =
        options.where((option) => option.id == _picked).firstOrNull ??
        options.first;
    final selectedEntry = widget.models[options.indexOf(selected)];
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: contentImageMaxWidth),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          decoration: BoxDecoration(
            color: AppColors.code,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.partBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.imagePickTitle,
                style: TextStyle(color: AppColors.textMuted, fontSize: 12.5),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Flexible(
                    child: _imagePicker(
                      context,
                      models: widget.models,
                      accounts: widget.accounts,
                      options: options,
                      selected: selected,
                      label: _sourceFor(
                        selectedEntry.provider,
                        selectedEntry.model,
                        accounts: widget.accounts,
                      ).label,
                      onSelected: (option) =>
                          setState(() => _picked = option.id),
                    ),
                  ),
                  const SizedBox(width: 12),
                  IdeButton(
                    label: l10n.imagePickDecline,
                    secondary: true,
                    onPressed: () => ImagePicks.instance.decline(widget.callId),
                  ),
                  const SizedBox(width: 6),
                  IdeButton(
                    label: l10n.imagePickGenerate,
                    onPressed: () =>
                        ImagePicks.instance.pick(widget.callId, selected.id),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Keep the action slots in place so hovering never moves the title.
class _HoverActions extends StatelessWidget {
  const _HoverActions({required this.child, required this.hovered});

  final Widget child;
  final ValueListenable<bool> hovered;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: hovered,
    builder: (context, shown, child) => IgnorePointer(
      ignoring: !shown,
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: const Duration(milliseconds: 120),
        child: child,
      ),
    ),
    child: child,
  );
}

/// Makes the model a step's pictures were made with the default.
class _DefaultButton extends StatelessWidget {
  const _DefaultButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: hovered ? AppColors.hover : null,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: AppColors.borderStrong),
            ),
            child: Text(
              context.l10n.imageSetDefault,
              style: TextStyle(color: AppColors.text, fontSize: 12),
            ),
          ),
        ),
      ),
    );
  }
}

/// The places of [count] pictures being made.
class _Making extends StatelessWidget {
  const _Making({required this.count, required this.aspectRatio});

  final int count;
  final double aspectRatio;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < count; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            ContentImagePlaceholder(aspectRatio: aspectRatio),
          ],
        ],
      ),
    );
  }
}
