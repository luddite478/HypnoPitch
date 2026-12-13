import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import 'screens/main_navigation_screen.dart';
import 'screens/sequencer_screen.dart';
import 'config/feature_flags.dart';
import 'utils/pattern_name_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'state/audio_player_state.dart';
import 'state/library_state.dart';
import 'state/library_samples_state.dart';
import 'state/patterns_state.dart';
import 'state/sequencer/table.dart';
import 'state/sequencer/playback.dart';
import 'state/sequencer/sample_bank.dart';
import 'state/sequencer_version_state.dart';
import 'state/app_state.dart';
import 'state/app_theme_state.dart';
import 'utils/app_colors.dart';
import 'services/local_pattern_service.dart';
import 'services/local_library_service.dart';
import 'services/cache/working_state_cache_service.dart';
import 'services/tutorial_service.dart';
import 'services/tutorial_prefs_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);
  await dotenv.load(fileName: ".env");
  GoogleFonts.config.allowRuntimeFetching = false;

  // Apply DevHttpOverrides for stage environment to trust self-signed certificates
  final env = dotenv.env['ENV'] ?? '';
  if (env == 'stage') {
    HttpOverrides.global = DevHttpOverrides();
  }

  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        // Audio and library management
        ChangeNotifierProvider(create: (context) => AudioPlayerState()),
        ChangeNotifierProvider(create: (context) => LibraryState()),
        ChangeNotifierProvider(create: (context) => LibrarySamplesState()),
        ChangeNotifierProvider(create: (context) => AppState()),

        // Pattern management (replaces thread/collaboration)
        ChangeNotifierProvider(create: (context) => PatternsState()),

        // Sequencer states
        ChangeNotifierProvider(create: (context) => SequencerVersionState()),
        ChangeNotifierProvider(create: (context) => TableState()),
        ChangeNotifierProvider(
          create: (context) => PlaybackState(
            Provider.of<TableState>(context, listen: false),
          ),
        ),
        ChangeNotifierProvider(create: (context) => SampleBankState()),
      ],
      child: MaterialApp(
        title: 'HypnoPitch',
        debugShowCheckedModeBanner: false,
        theme: softPadSequencerUi ? softPadScoreTheme : charcoalScoreTheme,
        themeAnimationDuration: Duration.zero,
        builder: (context, child) => Stack(
          fit: StackFit.expand,
          children: [
            child!,
            if (AppColors.of(context).isScore)
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 1,
                child: IgnorePointer(
                  child: AnnotatedRegion<SystemUiOverlayStyle>(
                    value: SystemUiOverlayStyle(
                      statusBarColor: Colors.transparent,
                      statusBarBrightness: Brightness.dark,
                      statusBarIconBrightness: Brightness.light,
                    ),
                    sized: false,
                    child: SizedBox.expand(),
                  ),
                ),
              ),
          ],
        ),
        home: const MainPage(),
      ),
    );
  }
}

class MainPage extends StatefulWidget {
  const MainPage({super.key});

  @override
  State<MainPage> createState() => _MainPageState();
}

class _MainPageState extends State<MainPage> {
  bool _isLoading = true;
  Map<String, dynamic>? _initialSnapshot;
  String? _loadError;
  static const bool _clearStorageOnLaunch = bool.fromEnvironment(
    'CLEAR_STORAGE',
    defaultValue: false,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initializeApp();
    });
  }

  Future<void> _initializeApp() async {
    final patternsState = context.read<PatternsState>();
    final libraryState = context.read<LibraryState>();
    final appState = context.read<AppState>();
    debugPrint('🧪 [MAIN] CLEAR_STORAGE flag: $_clearStorageOnLaunch');
    await _applyClearStorageIfRequested(patternsState, libraryState);

    await Future.wait([
      patternsState.loadPatterns(),
      libraryState.loadLibrary(),
      appState.initialize(),
    ]);

    if (simpleSequencerUi && mounted) {
      try {
        if (!patternsState.hasLoaded) {
          throw StateError('Could not load the saved track.');
        }
        final prefs = await SharedPreferences.getInstance();
        final lastId = prefs.getString(PatternsState.lastOpenedPatternKey);
        final patterns = patternsState.patterns;
        final pattern = patterns.isEmpty
            ? await patternsState.createPattern(PatternNameGenerator.generate())
            : patterns.firstWhere((p) => p.id == lastId,
                orElse: () => patterns.first);
        if (pattern == null) throw StateError('Could not create the track.');
        await patternsState.setActivePattern(pattern);
        if (patternsState.activePattern?.id != pattern.id) {
          throw StateError('Could not open the track.');
        }
        final checkpoints = patternsState.getCheckpoints(pattern.id);
        if (checkpoints.isNotEmpty) _initialSnapshot = checkpoints.first.snapshot;
        _loadError = null;
      } catch (_) {
        _loadError = 'Could not open the track.';
      }
    }

    if (!mounted) return;
    setState(() {
      _isLoading = false;
    });

    debugPrint('✅ [MAIN] App initialized - loaded patterns and library');
  }

  Future<void> _applyClearStorageIfRequested(
    PatternsState patternsState,
    LibraryState libraryState,
  ) async {
    if (!_clearStorageOnLaunch) {
      return;
    }

    debugPrint('🗑️ [MAIN] CLEAR_STORAGE=true - clearing local app data');
    await Future.wait([
      LocalPatternService.clearAll(),
      LocalLibraryService.clearAll(),
      WorkingStateCacheService.clearAllWorkingStates(),
      TutorialPrefsService.clearKeyIncludingLegacy(
        TutorialService.hasLaunchedBeforeKey,
      ),
      TutorialPrefsService.remove(TutorialService.tutorialPromptDeclinedKey),
    ]);

    // Reset in-memory providers to ensure clean reload.
    patternsState.clear();
    libraryState.clear();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: AppColors.of(context).isScore
            ? AppColors.of(context).sequencerPageBackground
            : Colors.white,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Spacer(),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    backgroundColor: AppColors.of(context).isScore
                        ? AppColors.of(context).sequencerBorder
                        : Colors.grey[200],
                    valueColor: AlwaysStoppedAnimation<Color>(
                        AppColors.of(context).isScore
                            ? AppColors.of(context).sequencerAccent
                            : const Color(0xFF333333)),
                    minHeight: 3,
                  ),
                ),
                const Spacer(),
              ],
            ),
          ),
        ),
      );
    }

    if (!simpleSequencerUi) return const MainNavigationScreen();
    if (_loadError != null) {
      return Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () {
              setState(() => _isLoading = true);
              _initializeApp();
            },
            child: Text('$_loadError Try again'),
          ),
        ),
      );
    }
    return PatternScreen(initialSnapshot: _initialSnapshot);
  }
}

/// HTTP overrides for development environment
class DevHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..badCertificateCallback =
          (X509Certificate cert, String host, int port) => true;
  }
}
