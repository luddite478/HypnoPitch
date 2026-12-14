import 'dart:math' as math;
import '../../../config/feature_flags.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../../state/sequencer/playback.dart';
import '../../../state/sequencer/table.dart';
import '../../../state/sequencer/ui_selection.dart';
import '../../../utils/app_colors.dart';

class SectionManagementWidget extends StatelessWidget {
  const SectionManagementWidget({super.key});

  // Responsive sizing percentages
  static const double _paddingPercent = 0.025;
  static const double _innerPaddingPercent = 0.02;
  static const double _sectionWidthPercent = 0.28;
  static const double _gapWidthPercent = 0.065;
  static const double _sectionHeightPercent = 0.84;
  static const double _minSectionWidth = 56.0;
  static const double _maxSectionWidth = 84.0;
  static const double _minGapWidth = 24.0;
  static const double _maxGapWidth = 40.0;
  static const double _maxSectionHeight = 64.0;

  @override
  Widget build(BuildContext context) {
    return Consumer3<TableState, PlaybackState, UiSelectionState>(
      builder: (context, tableState, playbackState, uiSelection, child) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final panelHeight = constraints.maxHeight;
            final panelWidth = constraints.maxWidth;

            final padding = panelHeight * _paddingPercent;
            final innerHeight = panelHeight - (padding * 2);
            final innerHeightAdj = innerHeight - 2;
            final sectionTapeHeight = (innerHeightAdj * _sectionHeightPercent)
                .clamp(0.0, _maxSectionHeight);
            final sectionNumberFontSize =
                (sectionTapeHeight * 0.36).clamp(15.0, 24.0);

            return Container(
              padding: EdgeInsets.all(padding),
              decoration: BoxDecoration(
                color: AppColors.of(context).sequencerSurfaceRaised,
                borderRadius: AppColors.of(context).panelRadius(),
                border: Border.all(
                    color: AppColors.of(context).sequencerBorder, width: 0.5),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.of(context).sequencerShadow,
                    blurRadius: 3,
                    offset: const Offset(0, 2),
                  ),
                  BoxShadow(
                    color: AppColors.of(context).sequencerSurfaceBase,
                    blurRadius: 1,
                    offset: const Offset(0, -1),
                  ),
                ],
              ),
              child: _buildSectionTape(
                context,
                tableState,
                playbackState,
                uiSelection,
                panelWidth,
                sectionTapeHeight,
                sectionNumberFontSize,
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSectionTape(
    BuildContext context,
    TableState tableState,
    PlaybackState playbackState,
    UiSelectionState uiSelection,
    double panelWidth,
    double sectionHeight,
    double fontSize,
  ) {
    final sectionWidth = (panelWidth * _sectionWidthPercent)
        .clamp(_minSectionWidth, _maxSectionWidth);
    final gapWidth =
        (panelWidth * _gapWidthPercent).clamp(_minGapWidth, _maxGapWidth);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: panelWidth * _innerPaddingPercent,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: AppColors.of(context).sequencerSurfaceBase,
        borderRadius: AppColors.of(context).padRadius(6),
        border: Border.all(
            color: AppColors.of(context).sequencerBorder, width: 0.5),
      ),
      child: LayoutBuilder(
        builder: (context, tapeConstraints) {
          final maxHeight = tapeConstraints.maxHeight.isFinite
              ? tapeConstraints.maxHeight
              : sectionHeight;
          final minSafeHeight = maxHeight < 28 ? maxHeight : 28.0;
          final safeSectionHeight =
              (sectionHeight > 0 ? sectionHeight : maxHeight)
                  .clamp(minSafeHeight, maxHeight);

          final target = tableState.uiSelectedSection;
          return Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.hardEdge,
                  child: SizedBox(
                    height: safeSectionHeight,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: _buildSectionElements(
                        context,
                        tableState,
                        playbackState,
                        uiSelection,
                        sectionWidth,
                        gapWidth,
                        safeSectionHeight,
                        fontSize,
                      ),
                    ),
                  ),
                ),
              ),
              if (tableState.canPasteSection(target))
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.of(context).sequencerText,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () {
                    if (tableState.pasteSection(target)) {
                      HapticFeedback.lightImpact();
                      uiSelection.setSectionCopyPlacement(false);
                    } else {
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                        const SnackBar(
                          content: Text('Could not replace the pattern.'),
                        ),
                      );
                    }
                  },
                  child: const Text('Paste over'),
                ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _buildSectionElements(
    BuildContext context,
    TableState tableState,
    PlaybackState playbackState,
    UiSelectionState uiSelection,
    double sectionWidth,
    double gapWidth,
    double sectionHeight,
    double fontSize,
  ) {
    final sectionsCount = tableState.sectionsCount;
    final isPlaying = playbackState.isPlaying;
    final currentPlayingSection = playbackState.currentSection;
    final selectedSection = uiSelection.selectedSection;
    final uiSelectedSection = tableState.uiSelectedSection;
    final insertingCopy =
        uiSelection.placingSectionCopy && tableState.hasCopiedSection;

    final elements = <Widget>[];

    for (int i = 0; i < sectionsCount; i++) {
      elements.add(
        _buildGap(
          context,
          i - 1,
          gapWidth,
          sectionHeight,
          tableState,
          uiSelection,
          insertingCopy,
          sectionsCount,
        ),
      );

      elements.add(
        _buildSectionCard(
          context,
          sectionIndex: i,
          isPlaying: isPlaying && i == currentPlayingSection,
          isSelected: selectedSection == i,
          isUiSelected: uiSelectedSection == i,
          fades: tableState.sectionFades(i),
          volume: tableState.sectionVolume(i),
          passDurationMs: tableState.getSectionStepCount(i) *
              15000 /
              math.max(1, playbackState.bpm),
          passes: math.max(1, playbackState.getSectionLoopsNum(i)),
          loopMode: !playbackState.songMode,
          width: sectionWidth,
          height: sectionHeight,
          fontSize: fontSize,
          onTap: () => _onSectionTap(i, playbackState, uiSelection),
        ),
      );
    }

    elements.add(
      _buildGap(
        context,
        sectionsCount - 1,
        gapWidth,
        sectionHeight,
        tableState,
        uiSelection,
        insertingCopy,
        sectionsCount,
      ),
    );

    return elements;
  }

  Widget _buildSectionCard(
    BuildContext context, {
    required int sectionIndex,
    required bool isPlaying,
    required bool isSelected,
    required bool isUiSelected,
    required ({int fadeIn, int fadeOut}) fades,
    required int volume,
    required double passDurationMs,
    required int passes,
    required bool loopMode,
    required double width,
    required double height,
    required double fontSize,
    required VoidCallback onTap,
  }) {
    final colors = AppColors.of(context);
    if (simpleSequencerUi) {
      const ink = Color(0xFFF0F3F6);
      const playingInk = Color(0xFFA5E4CA);
      final fill = isSelected
          ? const Color(0xFF3C566D)
          : isPlaying || isUiSelected
              ? const Color(0xFF323B42)
              : const Color(0xFF292A2C);
      return Semantics(
        label: 'Section ${sectionIndex + 1}${isPlaying ? ', playing' : ''}, '
            '$volume% volume, fade in ${fades.fadeIn} milliseconds, '
            'fade out ${fades.fadeOut} milliseconds',
        button: true,
        selected: isSelected,
        onTap: onTap,
        excludeSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: colors.padRadius(5),
            child: AnimatedContainer(
              key: ValueKey('section-card-$sectionIndex'),
              duration: const Duration(milliseconds: 140),
              width: width,
              height: height,
              margin: const EdgeInsets.symmetric(horizontal: 1),
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 7),
              decoration:
                  BoxDecoration(color: fill, borderRadius: colors.padRadius(5)),
              child: Column(
                children: [
                  Expanded(
                    flex: 5,
                    child: Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '${sectionIndex + 1}',
                                style: TextStyle(
                                  color: ink,
                                  fontSize: fontSize,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (isPlaying)
                          const Icon(Icons.play_arrow_rounded,
                              color: playingInk, size: 16),
                      ],
                    ),
                  ),
                  const SizedBox(height: 3),
                  Expanded(
                    flex: 7,
                    child: CustomPaint(
                      key: ValueKey('section-envelope-$sectionIndex'),
                      painter: _SectionEnvelopePainter(
                        fadeInMs: fades.fadeIn,
                        fadeOutMs: fades.fadeOut,
                        volume: volume / 100,
                        passDurationMs: passDurationMs,
                        passes: passes,
                        loopMode: loopMode,
                        color: const Color(0xFFAFC6D8),
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final apertureColor = isUiSelected
        ? AppColors.of(context).sequencerSurfaceRaised
        : AppColors.of(context).sequencerCellEmpty;
    final numberColor = isPlaying
        ? AppColors.of(context).sequencerAccent
        : (isUiSelected
            ? AppColors.of(context).sequencerText
            : AppColors.of(context).sequencerLightText);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: width,
        height: height,
        margin: const EdgeInsets.symmetric(horizontal: 1),
        decoration: BoxDecoration(
          color: AppColors.of(context).sequencerSurfaceBase,
          borderRadius: AppColors.of(context).padRadius(5),
          border: simpleSequencerUi
              ? null
              : Border.all(
                  color: AppColors.of(context).sequencerBorder.withOpacity(0.7),
                  width: 1,
                ),
          boxShadow: [
            BoxShadow(
              color: AppColors.of(context).sequencerShadow.withOpacity(0.65),
              blurRadius: 4,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 3),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          width: double.infinity,
          height: double.infinity,
          decoration: BoxDecoration(
            color: apertureColor,
            borderRadius: AppColors.of(context).padRadius(3),
            border: simpleSequencerUi
                ? null
                : Border.all(
                    color: isSelected
                        ? AppColors.of(context).sequencerSelectionBorder
                        : AppColors.of(context)
                            .sequencerBorder
                            .withOpacity(0.7),
                    width: isSelected ? 2.5 : 1,
                  ),
            boxShadow: [
              BoxShadow(
                color: AppColors.of(context).sequencerShadow.withOpacity(0.45),
                blurRadius: 0,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${sectionIndex + 1}',
                style: TextStyle(
                  color: numberColor,
                  fontSize: fontSize,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.5,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGap(
    BuildContext context,
    int gapIndex,
    double width,
    double height,
    TableState tableState,
    UiSelectionState uiSelection,
    bool insertingCopy,
    int sectionsCount,
  ) {
    final colors = AppColors.of(context);
    final location = sectionsCount == 0
        ? ''
        : gapIndex < 0
            ? ' before section 1'
            : gapIndex == sectionsCount - 1
                ? ' after section $sectionsCount'
                : ' between sections ${gapIndex + 1} and ${gapIndex + 2}';
    final label =
        '${insertingCopy ? 'Insert section copy' : 'Add empty section'}$location';
    void onTap() =>
        _onGapTap(context, gapIndex, tableState, uiSelection, insertingCopy);
    return Semantics(
      label: label,
      button: true,
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        key: ValueKey('section-gap-${gapIndex + 1}'),
        onTap: onTap,
        child: Container(
          width: width,
          height: height,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            color: colors.sequencerSurfaceBase,
            borderRadius: colors.padRadius(5),
            border: Border.all(
              color: colors.sequencerBorder.withValues(alpha: 0.65),
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Icon(
                Icons.add_rounded,
                color: insertingCopy
                    ? colors.sequencerAccent
                    : colors.sequencerLightText.withValues(alpha: .72),
                size: (height * 0.34).clamp(14.0, 24.0),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _onSectionTap(
    int index,
    PlaybackState playbackState,
    UiSelectionState uiSelection,
  ) {
    HapticFeedback.lightImpact();
    uiSelection.selectSection(index);
    playbackState.selectSection(index);
  }

  void _onGapTap(
    BuildContext context,
    int gapIndex,
    TableState tableState,
    UiSelectionState uiSelection,
    bool insertingCopy,
  ) {
    final inserted = insertingCopy
        ? tableState.pasteSectionAfter(gapIndex)
        : tableState.addSectionAfter(gapIndex);
    if (inserted) {
      HapticFeedback.lightImpact();
      uiSelection.selectSection(tableState.uiSelectedSection);
    } else if (insertingCopy) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Could not insert the section copy.')),
      );
    }
  }
}

class _SectionEnvelopePainter extends CustomPainter {
  const _SectionEnvelopePainter({
    required this.fadeInMs,
    required this.fadeOutMs,
    required this.volume,
    required this.passDurationMs,
    required this.passes,
    required this.loopMode,
    required this.color,
  });

  final int fadeInMs;
  final int fadeOutMs;
  final double volume;
  final double passDurationMs;
  final int passes;
  final bool loopMode;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (passDurationMs <= 0 || size.height <= 2 || size.width <= 1) return;
    final durationMs = passDurationMs * passes;
    // Match the render envelope: Loop confines each fade to its outer pass.
    var fadeIn = fadeInMs.toDouble();
    var fadeOut = fadeOutMs.toDouble();
    if (loopMode && passes > 1) {
      fadeIn = math.min(fadeIn, passDurationMs);
      fadeOut = math.min(fadeOut, passDurationMs);
    }
    if (fadeIn + fadeOut > durationMs) {
      fadeIn *= durationMs / (fadeIn + fadeOut);
      fadeOut = durationMs - fadeIn;
    }
    final bottom = size.height - 1;
    final height = (size.height - 2) * volume;
    final outline = Path()..moveTo(0, fadeIn == 0 ? bottom - height : bottom);
    double rise(double t) => .5 - .5 * math.cos(math.pi * t);
    if (fadeIn > 0) {
      for (var i = 1; i <= 16; i++) {
        final t = i / 16;
        outline.lineTo(
            size.width * fadeIn / durationMs * t, bottom - height * rise(t));
      }
    }
    final outStart = 1 - fadeOut / durationMs;
    outline.lineTo(size.width * outStart, bottom - height);
    if (fadeOut > 0) {
      for (var i = 1; i <= 16; i++) {
        final t = i / 16;
        outline.lineTo(size.width * (outStart + t * (1 - outStart)),
            bottom - height * rise(1 - t));
      }
    }
    final area = Path.from(outline)
      ..lineTo(size.width, bottom)
      ..lineTo(0, bottom)
      ..close();
    canvas.drawPath(area, Paint()..color = color.withValues(alpha: .24));
    canvas.drawPath(
        outline,
        Paint()
          ..color = color.withValues(alpha: .8)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
  }

  @override
  bool shouldRepaint(_SectionEnvelopePainter oldDelegate) =>
      fadeInMs != oldDelegate.fadeInMs ||
      fadeOutMs != oldDelegate.fadeOutMs ||
      volume != oldDelegate.volume ||
      passDurationMs != oldDelegate.passDurationMs ||
      passes != oldDelegate.passes ||
      loopMode != oldDelegate.loopMode ||
      color != oldDelegate.color;
}
