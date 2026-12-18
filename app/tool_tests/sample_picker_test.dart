// The player exposes its test platform through a transitive dependency.
// ignore_for_file: depend_on_referenced_packages

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/state/sequencer/sample_browser.dart';
import 'package:hypnopitch/utils/log.dart';
import 'package:hypnopitch/widgets/sequencer/v1/sample_selection_widget.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:provider/provider.dart';

void main() {
  setUp(() => Log.setLogLevel(LogLevel.debug));

  testWidgets('auditions rows and navigates one sample at a time',
      (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const audioSession = MethodChannel('com.ryanheise.audio_session');
    messenger.setMockMethodCallHandler(audioSession, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(audioSession, null));

    final plugin = _AudioPlatform();
    final originalPlatform = JustAudioPlatform.instance;
    JustAudioPlatform.instance = plugin;
    addTearDown(() => JustAudioPlatform.instance = originalPlatform);

    final browser = _Browser();
    addTearDown(browser.dispose);
    await _showPicker(tester, browser);

    IconButton control(String label) =>
        tester.widget<IconButton>(find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == label,
        ));

    expect(control('Previous sample').onPressed, isNull);
    expect(find.byTooltip('Play sample'), findsOneWidget);
    expect(find.byTooltip('Stop preview'), findsNothing);
    final toggleCenter = tester.getCenter(find.byTooltip('Play sample'));
    expect(find.text('SELECT'), findsNWidgets(3));

    Future<void> tapPreview(Finder finder) async {
      await tester.tap(finder);
      // Flush the player's decoder release and load across both clocks.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
    }

    await tapPreview(find.text('Second sound'));
    expect(_isHighlighted(tester, 'Second sound'), isTrue);
    expect(plugin.played, ['/Second sound.wav']);
    expect(find.byTooltip('Play sample'), findsNothing);
    expect(tester.getCenter(find.byTooltip('Stop preview')), toggleCenter);

    await tapPreview(find.byTooltip('Next sample'));
    expect(plugin.played.last, '/Third sound.wav');
    expect(control('Next sample').onPressed, isNull);
    expect(_isHighlighted(tester, 'Third sound'), isTrue);

    plugin.current!.finish();
    await tester.pumpAndSettle();
    expect(plugin.played, ['/Second sound.wav', '/Third sound.wav']);
    expect(find.byTooltip('Stop preview'), findsNothing);
    expect(control('Play sample').onPressed, isNotNull);
    expect(_isHighlighted(tester, 'Third sound'), isTrue);

    await tapPreview(find.byTooltip('Previous sample'));
    await tester.tap(find.byTooltip('Stop preview'));
    await tester.pumpAndSettle();
    expect(plugin.played.last, '/Second sound.wav');
    expect(control('Play sample').onPressed, isNotNull);
    expect(_isHighlighted(tester, 'Second sound'), isTrue);

    await tapPreview(find.byTooltip('Play sample'));
    expect(plugin.played.last, '/Second sound.wav');
    expect(plugin.played.length, 4);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(plugin.current, isNull);
  });

  testWidgets('keeps controls usable at narrow widths and large text',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(220, 270);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final browser = _Browser(targetSamplePath: '/Third sound.wav');
    addTearDown(browser.dispose);

    await _showPicker(tester, browser,
        textScaler: const TextScaler.linear(2.5));

    expect(tester.takeException(), isNull);
    expect(_isHighlighted(tester, 'Third sound'), isTrue);
    expect(find.byTooltip('Next sample'), findsOneWidget);
    expect(find.text('SELECT'), findsWidgets);
  });

  testWidgets('cell commands show uppercase labels without symbols',
      (tester) async {
    final browser = _Browser(targetStep: 0, targetCol: 0);
    addTearDown(browser.dispose);
    await _showPicker(tester, browser);

    expect(find.text('NOTE OFF'), findsOneWidget);
    expect(find.text('FADE'), findsOneWidget);
    expect(find.textContaining('==='), findsNothing);
    expect(find.textContaining('~~~'), findsNothing);
  });
}

Future<void> _showPicker(
  WidgetTester tester,
  SampleBrowserState browser, {
  TextScaler textScaler = TextScaler.noScaling,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: textScaler),
        child: ChangeNotifierProvider<SampleBrowserState>.value(
          value: browser,
          child: const Scaffold(body: SampleSelectionWidget()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

bool _isHighlighted(WidgetTester tester, String sample) {
  final semantics = find.ancestor(
    of: find.text(sample),
    matching: find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.selected == true,
    ),
  );
  return semantics.evaluate().isNotEmpty;
}

class _Browser extends SampleBrowserState {
  _Browser({this.targetSamplePath, this.targetStep, this.targetCol});

  @override
  final String? targetSamplePath;

  @override
  final int? targetStep;

  @override
  final int? targetCol;

  @override
  bool get isLoading => false;

  @override
  final currentItems = [
    for (final name in ['First sound', 'Second sound', 'Third sound'])
      SampleItem(
        name: name,
        isFolder: false,
        path: '/$name.wav',
        sampleId: name,
        isCustom: true,
      ),
  ];
}

class _AudioPlatform extends JustAudioPlatform {
  final played = <String>[];
  _AudioPlayer? current;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    return current = _AudioPlayer(request.id, played);
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async {
    final player = current;
    current = null;
    player?.finish();
    await player?.events.close();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async =>
      DisposeAllPlayersResponse();
}

class _AudioPlayer extends AudioPlayerPlatform {
  _AudioPlayer(super.id, this.played);

  final List<String> played;
  final events = StreamController<PlaybackEventMessage>.broadcast();
  late String path;
  Completer<PlayResponse>? _playing;

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    path = Uri.parse(
      (request.audioSourceMessage as UriAudioSourceMessage).uri,
    ).toFilePath();
    const duration = Duration(seconds: 1);
    Timer(const Duration(milliseconds: 10), () {
      if (events.isClosed) return;
      events.add(PlaybackEventMessage(
        processingState: ProcessingStateMessage.ready,
        updateTime: DateTime.now(),
        updatePosition: Duration.zero,
        bufferedPosition: duration,
        duration: duration,
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ));
    });
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) {
    played.add(path);
    return (_playing = Completer()).future;
  }

  void finish() {
    _playing?.complete(PlayResponse());
    _playing = null;
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    expect(request.loopMode, LoopModeMessage.off);
    return SetLoopModeResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async =>
      SetShuffleModeResponse();
}
