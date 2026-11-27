import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hypnopitch/screens/projects_settings_screen.dart';
import 'package:hypnopitch/state/app_state.dart';
import 'package:provider/provider.dart';

class _App extends AppState {
  @override
  bool get showRunTutorialButtonOnProjectsSettings => true;
}

void main() {
  testWidgets('Projects settings shows only the original tutorial with square buttons',
      (tester) async {
    final app = _App();
    addTearDown(app.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: app,
        child: const MaterialApp(home: ProjectsSettingsScreen()),
      ),
    );

    final tutorial = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Run tutorial'),
    );
    expect(find.byType(ElevatedButton), findsOneWidget);
    final privacy = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Privacy Policy'),
    );
    for (final button in [tutorial, privacy]) {
      final shape = button.style!.shape!.resolve({}) as RoundedRectangleBorder;
      expect(shape.borderRadius, BorderRadius.zero);
    }
  });
}
