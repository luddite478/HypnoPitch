import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'sound_grid_widget.dart';
import 'sound_grid_side_control_widget.dart';
import 'section_creation_overlay.dart';
import '../../../state/sequencer/table.dart';
import '../../../state/sequencer/playback.dart';
import '../../../state/sequencer/edit.dart';
import '../../../state/sequencer/section_settings.dart';
import '../../../utils/app_colors.dart';
import '../../../state/sequencer/mic_recording.dart';
import 'microphone_editor_lock.dart';

// Body element modes for switching between different content
enum SequencerBodyMode {
  soundGrid,
  sampleSelection,
  sampleBrowser,
}

// Report the snap destination when the finger lifts so audio can start
// while the page is still settling. This pager uses full-width pages.
class _SectionPagePhysics extends PageScrollPhysics {
  const _SectionPagePhysics(this.onSnap, {super.parent});

  final ValueChanged<int> onSnap;

  @override
  _SectionPagePhysics applyTo(ScrollPhysics? ancestor) =>
      _SectionPagePhysics(onSnap, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    final simulation = super.createBallisticSimulation(position, velocity);
    if (simulation is ScrollSpringSimulation && position is PageMetrics) {
      final page = position.page;
      if (page != null) {
        final threshold = toleranceFor(position).velocity;
        onSnap((page + (velocity.abs() > threshold ? velocity.sign * .5 : 0))
            .round());
      }
    }
    return simulation;
  }
}

class SequencerBody extends StatefulWidget {
  final VoidCallback? onOpenNavMenu;
  final ValueChanged<Rect>? onTrackMenu;
  final VoidCallback? onSettings;

  const SequencerBody({
    super.key,
    this.onOpenNavMenu,
    this.onTrackMenu,
    this.onSettings,
  });

  // 🎯 SIZING CONFIGURATION - Easy to control layout proportions
  static const double sideControlWidthPercent =
      8.0; // Left side control takes 8% of total width
  static const double soundGridWidthPercent =
      89.0; // Sound grid takes 89% of total width
  static const double rightGutterWidthPercent =
      3.0; // Right gutter takes 3% of total width

  @override
  State<SequencerBody> createState() => _SequencerBodyState();
}

class _SequencerBodyState extends State<SequencerBody> {
  late final PageController _pageController;
  bool _pageUpdateScheduled = false;
  bool _pageSyncRequested = false;
  bool _jumpingToSelectedSection = false;
  bool _userDragging = false;
  int? _swipeSelection;

  late final TableState _tableState;
  late final SectionSettingsState _sectionSettingsState;
  int _prevSectionsCount = -1;
  int _prevUiSelectedSection = -1;

  @override
  void initState() {
    super.initState();
    final table = context.read<TableState>();
    final maxIndex = (table.sectionsCount - 1).clamp(0, TableState.maxSections);
    final initialPage = table.uiSelectedSection.clamp(0, maxIndex);
    _pageController = PageController(
      initialPage: initialPage,
      keepPage: false,
    );
    _tableState = table;
    _sectionSettingsState = context.read<SectionSettingsState>();
    _prevSectionsCount = _tableState.sectionsCount;
    _prevUiSelectedSection = _tableState.uiSelectedSection;
    _tableState.addListener(_onTableChangedForPageSync);
    _sectionSettingsState.addListener(_requestPageSync);
  }

  void _onTableChangedForPageSync() {
    final table = _tableState;
    final countChanged = table.sectionsCount != _prevSectionsCount;
    if (!countChanged &&
        table.uiSelectedSection == _prevUiSelectedSection) {
      return;
    }
    _prevSectionsCount = table.sectionsCount;
    _prevUiSelectedSection = table.uiSelectedSection;
    if (!countChanged && table.uiSelectedSection == _swipeSelection) return;
    _requestPageSync();
  }

  void _requestPageSync() {
    _pageSyncRequested = true;
    _schedulePageUpdate();
  }

  void _onSwipeSnap(int section) {
    if (!_userDragging) return;
    _userDragging = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_pageController.hasClients ||
          _userDragging ||
          _pageSyncRequested) {
        return;
      }
      _selectSwipedSection(section);
    });
  }

  void _selectSwipedSection(int section) {
    if (section < 0 ||
        section >= _tableState.sectionsCount ||
        section == _tableState.uiSelectedSection) {
      return;
    }
    if (context.read<MicRecordingState?>()?.lockEditor == true ||
        context.read<EditState>().isInSelectionMode) {
      if (!_pageController.position.isScrollingNotifier.value) {
        _showSelectedSection(_pageController.page);
      }
      return;
    }
    _swipeSelection = section;
    try {
      context.read<PlaybackState>().selectSection(section);
    } finally {
      _swipeSelection = null;
    }
  }

  void _schedulePageUpdate() {
    if (_pageUpdateScheduled) return;
    _pageUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pageUpdateScheduled = false;
      if (!mounted ||
          !_pageController.hasClients ||
          _pageController.position.isScrollingNotifier.value) {
        return;
      }

      final page = _pageController.page;
      // Native Song handoffs and other selection changes only move the grid.
      // An accepted selection during a scroll takes effect when it settles.
      if (_pageSyncRequested) {
        _pageSyncRequested = false;
        _showSelectedSection(page);
        return;
      }

      if (page != null) _selectSwipedSection(page.round());
    });
  }

  void _showSelectedSection(double? page) {
    if (_tableState.sectionsCount <= 0 ||
        _sectionSettingsState.isSectionCreationOpen) {
      return;
    }
    final target =
        _tableState.uiSelectedSection.clamp(0, _tableState.sectionsCount - 1);
    if (page == target) return;

    _jumpingToSelectedSection = true;
    try {
      _pageController.jumpToPage(target);
    } finally {
      _jumpingToSelectedSection = false;
    }
  }

  @override
  void dispose() {
    _tableState.removeListener(_onTableChangedForPageSync);
    _sectionSettingsState.removeListener(_requestPageSync);
    _pageController.dispose();
    super.dispose();
  }

  double _railWidth(BuildContext context) {
    final colors = AppColors.of(context);
    return colors.isScore
        ? colors.scoreRailWidth
        : MediaQuery.sizeOf(context).width *
            (SequencerBody.sideControlWidthPercent / 100);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // Horizontal scrollable content (sound grids + gutters)
        RepaintBoundary(
          child: Container(
            width: double.infinity,
            height: double.infinity,
            child: _buildHorizontalSectionView(context),
          ),
        ),

        // Fixed left side control positioned above scrollable content
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: _railWidth(context),
          child: MicrophoneEditorLock(
              child: SoundGridSideControlWidget(
            side: SideControlSide.left,
            onOpenNavMenu: widget.onOpenNavMenu,
            onTrackMenu: widget.onTrackMenu,
            onSettings: widget.onSettings,
          )),
        ),

        // Recording overlay removed - recordings now auto-save as messages
        // Section settings moved to multitask panel (no longer an overlay)

        // Value control overlay handled at screen level (to optionally include edit buttons)
      ],
    );
  }

  Widget _buildHorizontalSectionView(BuildContext context) {
    return Consumer<TableState>(
      builder: (context, tableState, child) {
        final micLocked = context.select<MicRecordingState?, bool>(
            (mic) => mic?.lockEditor ?? false);
        final screenWidth = MediaQuery.of(context).size.width;
        final colors = AppColors.of(context);
        final leftControlWidth = _railWidth(context) +
            (colors.isScore ? colors.scoreRailGap : 0);
        final itemWidth = screenWidth -
            leftControlWidth; // Sound grid + gutter takes remaining space

        // Create a PageView that shows current section + allows preview of adjacent sections
        return NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification.depth != 0 ||
                notification.metrics.axis != Axis.horizontal ||
                _jumpingToSelectedSection) {
              return false;
            }
            if (notification is ScrollUpdateNotification &&
                notification.dragDetails != null) {
              _userDragging = true;
            } else if (notification is ScrollEndNotification) {
              _userDragging = false;
              _schedulePageUpdate();
            }
            return false;
          },
          child: Consumer<EditState>(
            builder: (context, editState, _) => PageView.builder(
              controller: _pageController,
              pageSnapping: false,
              physics: micLocked || editState.isInSelectionMode
                  ? const NeverScrollableScrollPhysics()
                  : _SectionPagePhysics(_onSwipeSnap),
              itemCount:
                  tableState.sectionsCount + 1, // +1 for section creation
              itemBuilder: (context, index) {
                return Container(
                  width: itemWidth,
                  margin: EdgeInsets.only(
                      left:
                          leftControlWidth), // Leave space for fixed left control
                  child: Row(
                    children: [
                      // Sound grid area
                      Expanded(
                        flex: (SequencerBody.soundGridWidthPercent *
                                100 /
                                (SequencerBody.soundGridWidthPercent +
                                    SequencerBody.rightGutterWidthPercent))
                            .round(),
                        child: index < tableState.sectionsCount
                            ? _buildSectionGrid(context, tableState, index)
                            : SectionCreationOverlay(
                                onBack: () {
                                  _pageController.animateToPage(
                                    tableState.uiSelectedSection,
                                    duration: const Duration(milliseconds: 220),
                                    curve: Curves.easeOutCubic,
                                  );
                                },
                              ), // Show creation overlay as last item
                      ),

                      // Score uses the same inset at both edges of its note lanes.
                      if (!colors.isScore || index == tableState.sectionsCount)
                        Expanded(
                          flex: (SequencerBody.rightGutterWidthPercent *
                                  100 /
                                  (SequencerBody.soundGridWidthPercent +
                                      SequencerBody.rightGutterWidthPercent))
                              .round(),
                          child: Container(
                            decoration: BoxDecoration(
                              color: AppColors.of(context).sequencerPageBackground,
                              border: Border(
                                right: BorderSide(
                                  color: AppColors.of(context).sequencerBorder,
                                  width: 0.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildSectionGrid(
      BuildContext context, TableState tableState, int sectionIndex) {
    // Always show the actual grid widget - for previews, we'll temporarily load the section data
    return Consumer<TableState>(
      builder: (context, state, child) {
        if (sectionIndex == state.uiSelectedSection) {
          // Current section: normal interactive grid
          return const SampleGridWidget();
        } else {
          // Preview section: show grid but non-interactive and with preview data
          return _buildPreviewStackedCards(context, state, sectionIndex);
        }
      },
    );
  }

  Widget _buildPreviewStackedCards(
      BuildContext context, TableState tableState, int sectionIndex) {
    // For current section: use the real widget, for others: simple approach
    if (sectionIndex == tableState.uiSelectedSection) {
      return const SampleGridWidget();
    } else {
      return IgnorePointer(
        child: SampleGridWidget(sectionIndexOverride: sectionIndex),
      );
    }
  }
}
