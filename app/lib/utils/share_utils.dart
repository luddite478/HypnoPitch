import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:photo_manager/photo_manager.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/export/video_export_service.dart';
import '../widgets/sequencer_bottom_sheet.dart';
import 'app_colors.dart';

Future<PickedVideoVisualSource?> pickGalleryVisualWithAccessSheet({
  required BuildContext context,
  required VideoExportService videoExportService,
}) async {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    if (!context.mounted) return null;
    return _pickFromLimitedPhotoAccess(context);
  }

  return videoExportService.pickFromGallery();
}

Future<PickedVideoVisualSource?> _pickFromLimitedPhotoAccess(
  BuildContext context,
) async {
  return SequencerBottomSheet.show<PickedVideoVisualSource?>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) {
      return _LimitedPhotoAccessSheet(sheetContext: sheetContext);
    },
  );
}

class _LimitedPhotoAccessSheet extends StatefulWidget {
  const _LimitedPhotoAccessSheet({required this.sheetContext});

  final BuildContext sheetContext;

  @override
  State<_LimitedPhotoAccessSheet> createState() =>
      _LimitedPhotoAccessSheetState();
}

class _LimitedPhotoAccessSheetState extends State<_LimitedPhotoAccessSheet>
    with WidgetsBindingObserver {
  late Future<List<AssetEntity>> _assetsFuture;
  int _assetsFutureKey = 0;
  int _lastResumeReloadMs = 0;

  @override
  void initState() {
    super.initState();
    _assetsFuture = _loadLimitedPhotoAssets();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // After iOS “Manage selection” / Android permission UI, the activity may
      // resume before PhotoManager’s DB reflects new picks; delay + new Future.
      _scheduleReloadFromResume();
    }
  }

  void _scheduleReloadFromResume() {
    Future<void>(() async {
      await Future<void>.delayed(const Duration(milliseconds: 320));
      if (!mounted) return;
      // Avoid tight loops if resume fires often while this sheet is open.
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastResumeReloadMs < 500) return;
      _lastResumeReloadMs = now;
      setState(() {
        _assetsFutureKey++;
        _assetsFuture = _loadLimitedPhotoAssets();
      });
    });
  }

  void _replaceAssetsFuture() {
    setState(() {
      _assetsFutureKey++;
      _assetsFuture = _loadLimitedPhotoAssets();
    });
  }

  /// Native pickers can return before the limited library is updated. Show
  /// loading, wait, then load again so the grid updates without closing the sheet.
  Future<void> _reloadAfterManageSelectionFlow() async {
    _replaceAssetsFuture();
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await Future<void>.delayed(const Duration(milliseconds: 480));
    } else {
      await Future<void>.delayed(const Duration(milliseconds: 280));
    }
    if (!mounted) return;
    _replaceAssetsFuture();
  }

  Future<void> _onManageSelectionPressed() async {
    HapticFeedback.selectionClick();
    final state = await PhotoManager.getPermissionState(
      requestOption: _photoPermissionRequestOption,
    );
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        state == PermissionState.limited) {
      await PhotoManager.presentLimited(
        type: RequestType.common,
      );
    } else if (state == PermissionState.notDetermined ||
        state == PermissionState.limited) {
      await PhotoManager.requestPermissionExtend(
        requestOption: _photoPermissionRequestOption,
      );
    } else if (state == PermissionState.denied ||
        state == PermissionState.restricted) {
      await openAppSettings();
    }
    if (!mounted) return;
    await _reloadAfterManageSelectionFlow();
  }

  @override
  Widget build(BuildContext context) {
    final sheetContext = widget.sheetContext;
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.78,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SequencerBottomSheet.sectionLabel(context, 'Limited library access'),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
              child: Text(
                'Only media you included in the limited library selection appears here.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppColors.of(context).sequencerLightText,
                  fontSize: 15,
                  height: 1.35,
                ),
              ),
            ),
            Expanded(
              child: FutureBuilder<List<AssetEntity>>(
                key: ValueKey<int>(_assetsFutureKey),
                future: _assetsFuture,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'Could not load photos: ${snapshot.error}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: AppColors.of(context).sequencerLightText,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    );
                  }
                  if (!snapshot.hasData) {
                    return Center(
                      child: SizedBox(
                        width: 32,
                        height: 32,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            AppColors.of(context).sequencerAccent,
                          ),
                        ),
                      ),
                    );
                  }
                  final assets = snapshot.data!;
                  if (assets.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No selected photos or videos are available yet. Use Manage selection to add media.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: AppColors.of(context).sequencerLightText,
                            fontSize: 15,
                            height: 1.35,
                          ),
                        ),
                      ),
                    );
                  }
                  return GridView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      crossAxisSpacing: 3,
                      mainAxisSpacing: 3,
                    ),
                    itemCount: assets.length,
                    itemBuilder: (context, index) {
                      return _LimitedPhotoAssetTile(
                        asset: assets[index],
                        onSelected: (source) {
                          Navigator.of(sheetContext).pop(source);
                        },
                      );
                    },
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await _onManageSelectionPressed();
                      },
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                      label: const Text('Manage selection'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        openAppSettings();
                        if (sheetContext.mounted) {
                          Navigator.of(sheetContext).pop();
                        }
                      },
                      icon: const Icon(Icons.settings_outlined),
                      label: const Text('Settings'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<List<AssetEntity>> _loadLimitedPhotoAssets() async {
  final state = await PhotoManager.getPermissionState(
    requestOption: _photoPermissionRequestOption,
  );
  if (!state.hasAccess) return const <AssetEntity>[];

  final paths = await PhotoManager.getAssetPathList(
    onlyAll: true,
    type: RequestType.common,
  );
  if (paths.isEmpty) return const <AssetEntity>[];
  return paths.first.getAssetListPaged(page: 0, size: 200);
}

const _photoPermissionRequestOption = PermissionRequestOption(
  androidPermission: AndroidPermission(
    type: RequestType.common,
    mediaLocation: false,
  ),
);

class _LimitedPhotoAssetTile extends StatelessWidget {
  const _LimitedPhotoAssetTile({
    required this.asset,
    required this.onSelected,
  });

  final AssetEntity asset;
  final ValueChanged<PickedVideoVisualSource> onSelected;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: asset.thumbnailDataWithSize(
        const ThumbnailSize.square(300),
        quality: 82,
      ),
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        return InkWell(
          onTap: () async {
            final file = await asset.file;
            if (file == null || file.path.isEmpty) {
              if (!context.mounted) return;
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                const SnackBar(
                  content: Text('Unable to load selected media.'),
                ),
              );
              return;
            }
            onSelected(
              PickedVideoVisualSource(
                path: file.path,
                type: asset.type == AssetType.video
                    ? VideoVisualSourceType.video
                    : VideoVisualSourceType.photo,
              ),
            );
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (bytes == null)
                Container(
                  color: Colors.black12,
                  alignment: Alignment.center,
                  child: const CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Image.memory(bytes, fit: BoxFit.cover),
              if (asset.type == AssetType.video)
                Positioned(
                  right: 6,
                  bottom: 6,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.62),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.videocam,
                      color: Colors.white,
                      size: 14,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Non-dismissible progress while a long-running task runs (e.g. sound-wave
/// silent video generation). Pops the dialog in [finally] when [context] is
/// still mounted.
Future<T?> runWithBlockingProgressDialog<T>({
  required BuildContext context,
  required String message,
  required Future<T?> Function() task,
}) async {
  if (!context.mounted) return null;
  final navigator = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: AppColors.of(context).sequencerSurfaceRaised,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(1.0),
          side: BorderSide(
            color: AppColors.of(context).sequencerBorder,
            width: 0.5,
          ),
        ),
        content: Row(
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                valueColor: AlwaysStoppedAnimation<Color>(
                  AppColors.of(context).sequencerAccent,
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: AppColors.of(context).sequencerText,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  try {
    return await task();
  } finally {
    if (context.mounted) {
      navigator.pop();
    }
  }
}

/// Like [runWithBlockingProgressDialog], but the dialog appears only after
/// [deferDialogDelay]. Instant completions (e.g. sound-wave disk cache hit)
/// never flash the overlay.
Future<T?> runWithDeferredBlockingProgressDialog<T>({
  required BuildContext context,
  required String message,
  required Future<T?> Function() task,
  Duration deferDialogDelay = const Duration(milliseconds: 420),
}) async {
  if (!context.mounted) return null;
  final navigator = Navigator.of(context, rootNavigator: true);
  var dialogShown = false;

  final timer = Timer(deferDialogDelay, () {
    if (!context.mounted || dialogShown) return;
    dialogShown = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          backgroundColor: AppColors.of(context).sequencerSurfaceRaised,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(1.0),
            side: BorderSide(
              color: AppColors.of(context).sequencerBorder,
              width: 0.5,
            ),
          ),
          content: Row(
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    AppColors.of(context).sequencerAccent,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(
                    color: AppColors.of(context).sequencerText,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  });

  try {
    return await task();
  } finally {
    timer.cancel();
    if (dialogShown && context.mounted) {
      navigator.pop();
    }
  }
}

/// Shown when video export is cancelled, no file was selected, or iOS
/// blocked access. After "Don’t Allow" for Photos or Camera, iOS will not
/// show the system prompt again until the user enables access in
/// **Settings → HypnoPitch** (or resets permissions).
void showNoVisualPickedForExportMessage(BuildContext context) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;

  messenger.showSnackBar(
    const SnackBar(
      content: Text('Video export did not complete. Try again.'),
      duration: Duration(seconds: 4),
    ),
  );
}

Rect getSharePositionOrigin(BuildContext context) {
  final renderObject = context.findRenderObject();
  if (renderObject is RenderBox && renderObject.hasSize) {
    return renderObject.localToGlobal(Offset.zero) & renderObject.size;
  }

  // iOS/iPad share sheets require a source rect; use a safe fallback.
  return const Rect.fromLTWH(0, 0, 100, 100);
}
