import 'dart:async';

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
import '../kernel/kernel_types.dart';
import '../l10n/l10n.dart';
import '../models/antigravity_images.dart';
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

/// A call of `generate_image` (see image_tools.dart) as a step: its line,
/// which upstream and model (and masked subscription account, if any) make
/// them, then the pictures it made, whole, as the conversation's answer
/// would show them. While no image model is the default, it first asks which
/// to make them with ([ImagePicks]); while they are made, their places, as
/// big as they will be, a light sweeping across. Made with a model that is
/// not the default, its line offers to make it so; while the mouse is over
/// it, a faint button copies its prompt. It opens to what it answered (where
/// they were saved, or why it failed).
class ImageStep extends StatefulWidget {
  const ImageStep({
    super.key,
    required this.item,
    this.expanded = false,
    this.onToggle,
    this.accounts,
  });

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
        AntigravityImages.available,
        _accounts,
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
    final source = imageSourceOf(item, providers, accounts: accounts);
    final Widget? action;
    if (used == null ||
        item.status == ToolStatus.failed ||
        item.status == ToolStatus.denied ||
        providers.imageModels.every(
          (entry) => modelRef(entry.provider.id, entry.model.id) != used,
        )) {
      action = null;
    } else if (used != providers.imageModel) {
      action = _DefaultButton(
        onTap: () {
          setState(() => _madeDefault = true);
          unawaited(providers.setImageModel(used));
        },
      );
    } else if (_madeDefault) {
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        StepHeader(
          verb:
              item.label ??
              (asking
                  ? l10n.toolImageWaiting
                  : toolVerb(item.kind, status: item.status, l10n: l10n)),
          object: item.target,
          running: running && !asking,
          expanded: widget.expanded,
          onToggle: output.isEmpty ? null : widget.onToggle,
          icon: SvgPicture.asset(
            imageIcon,
            width: 14,
            height: 14,
            colorFilter: ColorFilter.mode(AppColors.textMuted, BlendMode.srcIn),
          ),
          action: prompt == null || asking
              ? action
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (action case final action?) ...[
                      action,
                      const SizedBox(width: 4),
                    ],
                    _PromptCopy(prompt: prompt, hovered: _hovered),
                  ],
                ),
        ),
        if (source != null) _ImageSourceMeta(source: source),
        if (widget.expanded && output.isNotEmpty)
          StepBody(child: Text(output, style: stepMono)),
        if (asking)
          _PickCard(
            callId: item.callId!,
            initial:
                item.input['model'] == AntigravityImages.ref ||
                    item.input['model'] == AntigravityImages.model.id
                ? AntigravityImages.ref
                : null,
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

/// Whether [item] asks the user to choose a model or confirm a named
/// native action that isn't the default ([ImageTools]'s choice). From the
/// moment its input is known, not once its call has come to the tool (the
/// agent's message comes first), until answered.
bool asksForModel(ToolCallItem item, ModelProviders providers) {
  final picks = ImagePicks.instance;
  final id = item.callId;
  if (id == null || picks.answered(id) || picks.runOf(id) != null) return false;
  if (picks.waiting(id)) return true;
  if (item.input['model'] case final String named when named.isNotEmpty) {
    return named == AntigravityImages.ref &&
        providers.imageModel != named &&
        AntigravityImages.available.value;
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
  bool includeAccount = true,
}) => ImageRunSource(
  providerName: provider.name,
  modelName: model.displayName,
  modelRef: modelRef(provider.id, model.id),
  providerId: provider.id,
  modelId: model.id,
  account: includeAccount
      ? maskedImageAccountFor(provider, model, accounts: accounts)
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

/// Subtle attribution line under an image step's header showing the channel,
/// model, and (for subscription upstreams) masked account.
class _ImageSourceMeta extends StatelessWidget {
  const _ImageSourceMeta({required this.source});

  final ImageRunSource source;

  @override
  Widget build(BuildContext context) {
    final providerId = source.providerId;
    final hasProvider =
        providerId != null &&
        (providerId == AntigravityImages.provider.id ||
            ModelProviders.current.provider(providerId) != null);
    return ChatUnselectable(
      child: Padding(
        padding: const EdgeInsets.only(left: 19, bottom: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasProvider) ...[
              ProviderIcon(providerId, size: 12, color: AppColors.textFaint),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                source.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.textFaint, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks which image model to make the pictures of call [callId] with: the
/// model picker's dropdown, then Generate (or not).
class _PickCard extends StatefulWidget {
  const _PickCard({
    required this.callId,
    required this.initial,
    required this.models,
    required this.accounts,
  });

  final String callId;
  final String? initial;
  final List<ImageModel> models;
  final CodexService accounts;

  @override
  State<_PickCard> createState() => _PickCardState();
}

class _PickCardState extends State<_PickCard> {
  late String? _picked = widget.initial;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final options = imageModelOptions(widget.models);
    if (options.isEmpty) {
      return IdeButton(
        label: l10n.imagePickDecline,
        secondary: true,
        onPressed: () => ImagePicks.instance.decline(widget.callId),
      );
    }
    final selected =
        options.where((option) => option.id == _picked).firstOrNull ??
        options.first;
    final selectedEntry =
        widget.models
            .where(
              (entry) =>
                  modelRef(entry.provider.id, entry.model.id) == selected.id,
            )
            .firstOrNull ??
        widget.models.first;
    final selectedLabel = _sourceFor(
      selectedEntry.provider,
      selectedEntry.model,
      accounts: widget.accounts,
    ).label;
    final accountsByProvider = <String, String>{};
    for (final (:provider, :model) in widget.models) {
      if (accountsByProvider.containsKey(provider.id)) {
        continue;
      }
      if (maskedImageAccountFor(provider, model, accounts: widget.accounts)
          case final masked?) {
        accountsByProvider[provider.id] = masked;
      }
    }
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
                    child: ComposerPicker(
                      options: options,
                      selected: selected,
                      label: selectedLabel,
                      describes: false,
                      alwaysShowGroups: accountsByProvider.isNotEmpty,
                      groupTrailingOf: accountsByProvider.isEmpty
                          ? null
                          : (group) => accountsByProvider[group.id],
                      menuWidth: accountsByProvider.isEmpty ? 260 : 300,
                      searchPlaceholder: l10n.modelsSearch,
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

/// Copies a step's prompt: there while the mouse is over the step, kept in
/// place (and its "copied" with it) while not.
class _PromptCopy extends StatelessWidget {
  const _PromptCopy({required this.prompt, required this.hovered});

  final String prompt;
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
    child: ChatUnselectable(
      child: CopyButton(text: prompt, tooltip: context.l10n.imageCopyPrompt),
    ),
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
