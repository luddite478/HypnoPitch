import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';
import '../../../utils/app_colors.dart';
import '../../../services/sample_asset_resolver.dart';
import '../../../utils/log.dart';
import '../../../state/sequencer/sample_browser.dart';
import '../../../state/sequencer/sample_bank.dart';
import '../../../state/sequencer/table.dart';
import '../../../ffi/table_bindings.dart';
import '../../../state/sequencer/edit.dart';
import '../../../state/app_state.dart';
import '../../pattern_recordings_overlay.dart';

Future<void> _selectSampleForCurrentTarget(
  BuildContext context, {
  required SampleBrowserState browserState,
  required SampleBankState sampleBankState,
  required SampleItem item,
}) async {
  final targetCol = browserState.targetCol;
  final targetStep = browserState.targetStep;
  final explicitBankSlot = browserState.targetBankSlot;
  final sampleId = item.sampleId;

  if (targetCol == null || sampleId == null) {
    browserState.hide();
    if (context.mounted) Navigator.of(context).pop();
    return;
  }

  int? resolvedSlot;
  var showSampleLimitDialog = false;

  // Cell-targeted selection should not overwrite an existing bank slot.
  // Resolve by sample id into a dedicated slot (or reuse same-id slot).
  if (targetStep != null) {
    resolvedSlot = await sampleBankState.loadSampleForCell(sampleId);
    if (!context.mounted) return;
    if (resolvedSlot == null) {
      if (!sampleBankState.hasFreeDedicatedSlot) {
        showSampleLimitDialog = true;
        Log.d(
            '❌ Dedicated sample bank full (1-${SampleBankState.previewSlot}), cannot load sample id=$sampleId');
      } else {
        Log.d('❌ Failed to load sample id=$sampleId (load error?)');
      }
    } else {
      final slot = resolvedSlot;
      Log.d(
        'Loading sample id=$sampleId into dedicated bank slot $slot (grid col $targetCol)',
      );
      final tableState = context.read<TableState>();
      final editState = context.read<EditState>();
      final abs = editState.getSelectedAbsoluteCells();
      if (editState.isInSelectionMode &&
          abs.length > 1 &&
          editState.micLaneSelection == null) {
        tableState.runCellBatchEdit(() {
          for (final c in abs) {
            tableState.setCell(c.step, c.col, slot, -1.0, -1.0);
          }
        });
      } else {
        tableState.setCell(targetStep, targetCol, slot, -1.0, -1.0);
      }
    }
  } else {
    // Explicit slot editing (sample bank context): keep existing behavior.
    final slot = explicitBankSlot ?? sampleBankState.activeSlot;
    if (slot >= 0 && slot < SampleBankState.maxSampleSlots) {
      Log.d('Loading sample id=$sampleId into explicit bank slot $slot');
      final success = await sampleBankState.loadSample(slot, sampleId);
      if (!context.mounted) return;
      if (success) {
        resolvedSlot = slot;
      }
    }
  }

  if (resolvedSlot == null) {
    debugPrint('❌ Failed to resolve/load sample slot for id=$sampleId');
  } else {
    debugPrint('✅ Sample loaded into slot $resolvedSlot');
    // Tutorial step verification: real sample assignment completed.
    context.read<AppState>().completeSampleSelectionStep();
  }

  browserState.hide();
  if (context.mounted) Navigator.of(context).pop();

  if (showSampleLimitDialog && context.mounted) {
    final userSlotsCount = SampleBankState.previewSlot;
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        final screenSize = MediaQuery.sizeOf(dialogContext);
        final dialogWidth =
            screenSize.width * PatternRecordingsOverlay.kDialogWidthFactor;
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: EdgeInsets.zero,
          child: Center(
            child: Container(
              width: dialogWidth,
              decoration: BoxDecoration(
                color: AppColors.of(context).sequencerSurfaceRaised,
                borderRadius: AppColors.of(context).panelRadius(1),
                border: Border.all(
                  color: AppColors.of(context).sequencerBorder,
                  width: 0.5,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 12),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: AppColors.of(context).sequencerBorder,
                          width: 0.5,
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Sample limit reached',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: AppColors.of(context).sequencerText,
                            ),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                        ),
                        IconButton(
                          icon:
                              Icon(Icons.close, color: AppColors.of(context).sequencerText),
                          onPressed: () => Navigator.of(dialogContext).pop(),
                          iconSize: 18,
                          padding: const EdgeInsets.all(6),
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
                    child: Text(
                      'You can load at most $userSlotsCount different samples '
                      '(slots 1-$userSlotsCount) in '
                      'this project. Remove a sample from the grid or unload '
                      'one from the bank to add a new sound.',
                      style: TextStyle(
                        fontSize: 16,
                        color: AppColors.of(context).sequencerLightText,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class SampleSelectionWidget extends StatefulWidget {
  const SampleSelectionWidget({super.key});

  @override
  State<SampleSelectionWidget> createState() => _SampleSelectionWidgetState();
}

class _SampleSelectionWidgetState extends State<SampleSelectionWidget> {
  static const _rowExtent = 50.0;
  static const _listPadding = 8.0;

  final _scrollController = ScrollController(keepScrollOffset: false);
  AudioPlayer? _player;
  Future<void> _previewCommands = Future.value();
  int _previewRequest = 0;
  String? _previewPath;
  bool _previewActive = false;
  bool _previewFailed = false;
  bool _assigning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final browser = context.read<SampleBrowserState>();
      final selected = browser.currentItems.indexWhere(
        (item) => item.path == browser.targetSamplePath,
      );
      if (selected >= 0) _revealRow(selected, animate: false);
    });
  }

  @override
  void dispose() {
    _previewRequest++;
    final player = _player;
    if (player != null) unawaited(player.dispose());
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _runPreviewCommand(
    int request,
    Future<void> Function() command,
  ) async {
    try {
      await command();
    } catch (error) {
      Log.d('Sample preview failed: $error');
      if (!mounted || request != _previewRequest) return;
      setState(() {
        _previewActive = false;
        _previewFailed = true;
      });
    }
  }

  void _playPreview(SampleItem item) {
    final request = ++_previewRequest;
    setState(() {
      _previewPath = item.path;
      _previewActive = true;
      _previewFailed = false;
    });

    // Serialize player loads/stops. A newer tap can invalidate a load before
    // it reaches play, and playback itself does not hold up the next command.
    _previewCommands = _previewCommands.then((_) async {
      if (request != _previewRequest) return;
      await _runPreviewCommand(request, () async {
        final player = _player ??= AudioPlayer(
          handleAudioSessionActivation: false,
          handleInterruptions: false,
        );
        await player.stop();
        if (request != _previewRequest) return;

        final path = item.isCustom
            ? item.path
            : await SampleAssetResolver.instance.copyAssetToTempFile(
                item.path,
                prefix: 'preview_${item.sampleId}_',
              );
        if (request != _previewRequest) return;
        if (path == null) throw StateError('Sample is unavailable');

        await player.setFilePath(path);
        if (request != _previewRequest) return;
        unawaited(_runPreviewCommand(request, () async {
          await player.play();
          if (mounted && request == _previewRequest) _stopPreview();
        }));
      });
    });
  }

  void _stopPreview() {
    if (!_previewActive && !_previewFailed) return;
    final request = ++_previewRequest;
    setState(() {
      _previewActive = false;
      _previewFailed = false;
    });

    _previewCommands = _previewCommands.then((_) async {
      if (request != _previewRequest) return;
      final player = _player;
      if (player != null) await _runPreviewCommand(request, player.stop);
    });
  }

  void _revealRow(int index, {bool animate = true}) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return;
    final rowTop = _listPadding + index * _rowExtent;
    final rowBottom = rowTop + _rowExtent;
    var target = position.pixels;
    if (rowTop < target) {
      target = rowTop - _listPadding;
    } else if (rowBottom > target + position.viewportDimension) {
      target = rowBottom - position.viewportDimension + _listPadding;
    }
    target = target.clamp(position.minScrollExtent, position.maxScrollExtent);
    if (target == position.pixels) return;
    if (animate) {
      unawaited(_scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      ));
    } else {
      _scrollController.jumpTo(target);
    }
  }

  Future<void> _assignSample(
    SampleBrowserState browser,
    SampleItem item,
  ) async {
    if (_assigning) return;
    _stopPreview();
    setState(() => _assigning = true);
    try {
      await _selectSampleForCurrentTarget(
        context,
        browserState: browser,
        sampleBankState: context.read<SampleBankState>(),
        item: item,
      );
    } finally {
      if (mounted) setState(() => _assigning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final browser = context.watch<SampleBrowserState>();
    final items = browser.currentItems;
    final files = items.where((item) => !item.isFolder).toList();
    final selectedPath = _previewPath ?? browser.targetSamplePath;
    final selectedIndex = files.indexWhere((item) => item.path == selectedPath);
    final nextIndex = selectedIndex + 1;

    void previewAt(int index) {
      final item = files[index];
      _playPreview(item);
      _revealRow(items.indexOf(item));
    }

    void openFolder(SampleItem item) {
      _stopPreview();
      browser.navigateToFolder(item.name, folderKey: item.folderKey);
    }

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _stopPreview();
      },
      child: ColoredBox(
        color: AppColors.of(context).sequencerSurfaceBase,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildNavBar(browser),
            if (!browser.isLoading && files.isNotEmpty)
              _buildPreviewControls(
                onPrevious: selectedIndex > 0 && !_assigning
                    ? () => previewAt(selectedIndex - 1)
                    : null,
                onPlay: !_assigning
                    ? () => previewAt(selectedIndex < 0 ? 0 : selectedIndex)
                    : null,
                onNext: nextIndex < files.length && !_assigning
                    ? () => previewAt(nextIndex)
                    : null,
              ),
            Expanded(
              child: browser.isLoading || items.isEmpty
                  ? _buildMessage(
                      browser.isLoading
                          ? 'Loading samples...'
                          : browser.assetErrorMessage ?? 'No samples found',
                    )
                  : files.isEmpty
                      ? _buildFolderGrid(items, openFolder)
                      : ListView.builder(
                          key: ValueKey(browser.currentPath.join('/')),
                          controller: _scrollController,
                          padding: const EdgeInsets.all(_listPadding),
                          itemExtent: _rowExtent,
                          itemCount: items.length,
                          itemBuilder: (context, index) {
                            final item = items[index];
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: item.isFolder
                                  ? _FolderTile(
                                      item: item,
                                      onTap: () => openFolder(item),
                                      compact: true,
                                    )
                                  : _SampleRow(
                                      name: item.name,
                                      selected: item.path == selectedPath,
                                      onPreview: _assigning
                                          ? null
                                          : () => _playPreview(item),
                                      onSelect: _assigning
                                          ? null
                                          : () => _assignSample(browser, item),
                                    ),
                            );
                          },
                        ),
            ),
            if (browser.targetStep != null && browser.targetCol != null)
              _buildCommandFooter(browser),
          ],
        ),
      ),
    );
  }

  Widget _buildCommandFooter(SampleBrowserState browser) {
    final colors = AppColors.of(context);

    void insert(CellCommand command) {
      final step = browser.targetStep;
      final col = browser.targetCol;
      if (_assigning || step == null || col == null) return;
      _stopPreview();
      final table = context.read<TableState>();
      final edit = context.read<EditState>();
      final selection = edit.getSelectedAbsoluteCells();
      if (edit.isInSelectionMode &&
          edit.micLaneSelection == null && selection.length > 1) {
        table.runCellBatchEdit(() {
          for (final cell in selection) {
            table.setCellCommand(cell.step, cell.col, command);
          }
        });
      } else {
        table.setCellCommand(step, col, command);
      }
      browser.hide();
      Navigator.of(context).pop();
    }

    return SizedBox(
      height: 44,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.sequencerBorder, width: .5)),
        ),
        child: Row(
          children: [
            for (final command in CellCommand.values) ...[
              if (command != CellCommand.values.first)
                VerticalDivider(width: 1, thickness: .5, color: colors.sequencerBorder),
              Expanded(
                child: TextButton(
                  onPressed: _assigning ? null : () => insert(command),
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(
                        text: '${command.symbol}  ',
                        style: TextStyle(
                          fontFamily: colors.monoFamily,
                          color: colors.sequencerLightText,
                        ),
                      ),
                      TextSpan(text: command.label),
                    ]),
                    style: TextStyle(color: colors.sequencerText, fontSize: 11),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildNavBar(SampleBrowserState browser) {
    final hasPath = browser.currentPath.isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: AppColors.of(context).sequencerBorder, width: 0.5),
        ),
      ),
      child: Row(
        children: [
          if (hasPath)
            IconButton(
              tooltip: 'Parent folder',
              onPressed: () {
                _stopPreview();
                browser.navigateBack();
              },
              icon: const Icon(Icons.arrow_back, size: 18),
              color: AppColors.of(context).sequencerText,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 40, minHeight: 36),
            ),
          Expanded(
            child: Text(
              hasPath
                  ? 'samples/${browser.currentPath.join('/')}/'
                  : 'samples/',
              style: TextStyle(
                color: AppColors.of(context).sequencerLightText,
                fontSize: 11,
                letterSpacing: 0.3,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewControls({
    required VoidCallback? onPrevious,
    required VoidCallback? onPlay,
    required VoidCallback? onNext,
  }) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceRaised,
        border: Border(
          bottom: BorderSide(color: AppColors.of(context).sequencerBorder, width: 0.5),
        ),
      ),
      child: Column(
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 162),
              child: Row(
                children: [
                  _previewButton(
                      'Previous sample', Icons.skip_previous, onPrevious),
                  _previewButton(
                    _previewActive ? 'Stop preview' : 'Play sample',
                    _previewActive ? Icons.stop_rounded : Icons.play_arrow,
                    _previewActive ? _stopPreview : onPlay,
                  ),
                  _previewButton('Next sample', Icons.skip_next, onNext),
                ],
              ),
            ),
          ),
          if (_previewFailed)
            Padding(
              padding: EdgeInsets.fromLTRB(8, 0, 8, 6),
              child: Text(
                'Unable to preview sample',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppColors.of(context).sequencerText, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  Widget _previewButton(String label, IconData icon, VoidCallback? action) {
    return Expanded(
      child: IconButton(
        tooltip: label,
        onPressed: action,
        icon: Icon(icon),
        iconSize: 22,
        color: AppColors.of(context).sequencerText,
        disabledColor: AppColors.of(context).sequencerText.withValues(alpha: 0.35),
        padding: EdgeInsets.zero,
      ),
    );
  }

  Widget _buildMessage(String message) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.folder_open,
                color: AppColors.of(context).sequencerLightText, size: 24),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.of(context).sequencerLightText,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFolderGrid(
    List<SampleItem> folders,
    ValueChanged<SampleItem> onOpen,
  ) {
    return GridView.builder(
      key: ValueKey(folders.first.path),
      padding: const EdgeInsets.all(8),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        childAspectRatio: 2,
      ),
      itemCount: folders.length,
      itemBuilder: (context, index) {
        final item = folders[index];
        return _FolderTile(item: item, onTap: () => onOpen(item));
      },
    );
  }
}

class _SampleRow extends StatelessWidget {
  const _SampleRow({
    required this.name,
    required this.selected,
    required this.onPreview,
    required this.onSelect,
  });

  final String name;
  final bool selected;
  final VoidCallback? onPreview;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context) {
    final background = selected
        ? Color.alphaBlend(AppColors.of(context).sequencerAccent.withValues(alpha: 0.28),
            AppColors.of(context).sequencerSurfaceBase)
        : AppColors.of(context).sequencerSurfaceBase;
    return Material(
      color: background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(1),
        side: BorderSide(color: AppColors.of(context).sequencerBorder, width: 0.5),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Semantics(
                selected: selected,
                child: InkWell(
                  onTap: onPreview,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.of(context).sequencerText,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(
              width: (constraints.maxWidth / 2).clamp(0.0, 72.0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                        color: AppColors.of(context).sequencerBorder, width: 0.5),
                  ),
                ),
                child: InkWell(
                  onTap: onSelect,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6),
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'SELECT',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.5,
                            color: AppColors.of(context).sequencerAccent,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FolderTile extends StatelessWidget {
  const _FolderTile({
    required this.item,
    required this.onTap,
    this.compact = false,
  });

  final SampleItem item;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final icon = Icon(Icons.folder, color: AppColors.of(context).sequencerAccent);
    final label = Text(
      item.name,
      style: TextStyle(
        color: AppColors.of(context).sequencerText,
        fontSize: 13,
        fontWeight: FontWeight.w500,
      ),
      maxLines: compact ? 1 : 2,
      overflow: TextOverflow.ellipsis,
      textAlign: compact ? TextAlign.start : TextAlign.center,
    );

    return Material(
      color: AppColors.of(context).sequencerSurfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: AppColors.of(context).padRadius(4),
        side: BorderSide(color: AppColors.of(context).sequencerBorder),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: compact
              ? Row(
                  children: [
                    icon,
                    const SizedBox(width: 8),
                    Expanded(child: label)
                  ],
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(child: FittedBox(child: icon)),
                    Flexible(child: label),
                  ],
                ),
        ),
      ),
    );
  }
}
