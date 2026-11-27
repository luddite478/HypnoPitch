import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import '../lib/state/sequencer/undo_redo.dart';

void main() {
  test(
      'pending restore disables repeat commands and projects acknowledged flags',
      () async {
    final gate = Completer<bool>();
    var flags = 3, actions = 0;
    final state = UndoRedoState(
      initialize: () {},
      cancel: () {},
      flags: () => flags,
      action: (redo) {
        expect(redo, false);
        actions++;
        return gate.future;
      },
    );
    await state.initialize();
    expect(state.canUndo && state.canRedo, true);
    final action = state.undo();
    expect(state.busy, true);
    expect(state.canUndo || state.canRedo, false);
    expect(await state.redo(), false);
    expect(actions, 1);
    flags = 2;
    gate.complete(true);
    expect(await action, true);
    expect(state.busy, false);
    expect(state.canUndo, false);
    expect(state.canRedo, true);
    expect(state.error, isNull);
    state.dispose();
  });

  test('failed restore retains native history availability and reports failure',
      () async {
    final state = UndoRedoState(
      initialize: () {},
      cancel: () {},
      flags: () => 1,
      action: (_) async => false,
    );
    await state.initialize();
    expect(await state.undo(), false);
    expect(state.canUndo, true);
    expect(state.error, contains('kept unchanged'));
    state.dispose();
  });

  test(
      'dispose cancels but waits for native resource release before reinitializing',
      () async {
    final gate = Completer<bool>();
    var cancellations = 0, initialized = false, released = false;
    final old = UndoRedoState(
      initialize: () {},
      flags: () => 1,
      cancel: () {
        cancellations++;
      },
      action: (_) => gate.future,
    );
    await old.initialize();
    final action = old.undo();
    old.dispose();
    expect(cancellations, 1);
    final next = UndoRedoState(
      initialize: () {
        initialized = true;
      },
      flags: () => 0,
      cancel: () {},
      action: (_) async => true,
    );
    final initialize = next.initialize();
    final wait = UndoRedoState.waitForPending().then((_) {
      released = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(initialized || released, false);
    gate.complete(false);
    expect(await action, false);
    await initialize;
    await wait;
    expect(initialized && released, true);
    next.dispose();
  });

  test('reentrant cancellation before dispatch does not start a native restore',
      () async {
    var actions = 0, cancellations = 0;
    final state = UndoRedoState(
      initialize: () {},
      flags: () => 1,
      cancel: () {
        cancellations++;
      },
      action: (_) async {
        actions++;
        return true;
      },
    );
    await state.initialize();
    state.addListener(() {
      if (state.busy) unawaited(UndoRedoState.cancelPendingAndWait());
    });
    expect(await state.undo(), false);
    expect(actions, 0);
    expect(cancellations, greaterThan(0));
    expect(state.error, isNull);
    state.dispose();
  });
}
