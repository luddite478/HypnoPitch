import 'dart:async';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import '../../ffi/undo_redo_bindings.dart';
import 'table.dart';

/// Native owns history and restoration. The isolate only invokes a native
/// command; the existing app timer projects its atomic availability flags.
class UndoRedoState extends ChangeNotifier {
  static Future<bool>? _pending;
  static void Function()? _cancelPending;
  final Future<bool> Function(bool) _action;
  final void Function() _cancel, _initialize;
  final int Function() _flags;
  bool _initialized = false, _disposed = false, _busy = false;
  bool _canUndo = false, _canRedo = false;
  String? error;

  final ValueNotifier<bool> canUndoNotifier = ValueNotifier(false);
  final ValueNotifier<bool> canRedoNotifier = ValueNotifier(false);

  UndoRedoState({
    Future<bool> Function(bool)? action,
    void Function()? cancel,
    void Function()? initialize,
    int Function()? flags,
  })  : _action = action ?? _nativeAction,
        _cancel = cancel ?? UndoRedoFfi.cancelPending,
        _initialize = initialize ?? UndoRedoFfi.init,
        _flags = flags ?? UndoRedoFfi.getFlags;

  static Future<bool> _nativeAction(bool redo) =>
      Isolate.run(redo ? UndoRedoFfi.redo : UndoRedoFfi.undo);

  static Future<void> waitForPending() async {
    final pending = _pending;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {/* The owner reports the failure. */}
    }
  }

  static Future<void> cancelPendingAndWait() async {
    _cancelPending?.call();
    await waitForPending();
  }

  Future<void> initialize() async {
    await waitForPending();
    if (_disposed) return;
    _initialize();
    _initialized = true;
    syncFromNative();
  }

  bool get busy => _busy;
  bool get canUndo => _canUndo;
  bool get canRedo => _canRedo;

  void syncFromNative() {
    if (_disposed || !_initialized) return;
    final flags = _busy ? 0 : _flags();
    final undo = (flags & 1) != 0, redo = (flags & 2) != 0;
    if (undo == _canUndo && redo == _canRedo) return;
    _canUndo = undo;
    _canRedo = redo;
    canUndoNotifier.value = undo;
    canRedoNotifier.value = redo;
    notifyListeners();
  }

  Future<bool> undo() => _run(false);
  Future<bool> redo() => _run(true);

  Future<bool> _run(bool redo) async {
    if (_disposed ||
        !_initialized ||
        _pending != null ||
        TableState.resizeBusyNotifier.value) return false;
    final completion = Completer<bool>();
    final pending = completion.future;
    _pending = pending;
    _busy = true;
    error = null;
    bool cancelled = false;
    _cancelPending = () {
      cancelled = true;
      _cancel();
    };
    syncFromNative();
    notifyListeners();
    bool success = false;
    try {
      if (!cancelled) success = await _action(redo);
    } catch (_) {
      success = false;
    } finally {
      completion.complete(success);
      if (identical(_pending, pending)) {
        _pending = null;
        _cancelPending = null;
      }
      if (!_disposed) {
        _busy = false;
        if (!success && !cancelled) {
          error =
              'Could not restore this edit. The current pattern was kept unchanged.';
        }
        syncFromNative();
        notifyListeners();
      }
    }
    return success;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(cancelPendingAndWait());
    canUndoNotifier.dispose();
    canRedoNotifier.dispose();
    super.dispose();
  }
}
