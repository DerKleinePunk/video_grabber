import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'grabber_config.dart';
import 'grabber_source.dart';

/// View type registered by native/src/grabber_view.cc.
const String grabberViewType = 'video_grabber/view';

/// What the source needs from the native library. A separate interface so
/// the tests can run without the library.
abstract class GrabberNativeApi {
  /// Registers the view type. false if the library is missing.
  bool register();

  /// State of the view as a GrabberStatus index, -1 if it does not exist
  /// (yet).
  int status(int viewId);

  /// Why the view has its state (e.g. "Device or resource busy"), null if
  /// there is no reason or the library is too old to tell.
  String? lastError(int viewId);
}

/// Where the library is looked up, in this order: VG_LIBRARY, then via
/// LD_LIBRARY_PATH (that is how carnine-frontend starts the bundle from
/// /opt/carnine/frontend), then lib/ below the working directory (test rig).
List<String> libraryCandidates(Map<String, String> environment) => [
  ?environment['VG_LIBRARY'],
  'libvideo_grabber_view.so',
  'lib/libvideo_grabber_view.so',
];

// From libc, so the package needs no dependency on package:ffi.
final ffi.Pointer<ffi.Void> Function(int) _malloc = ffi.DynamicLibrary.process()
    .lookupFunction<
      ffi.Pointer<ffi.Void> Function(ffi.Size),
      ffi.Pointer<ffi.Void> Function(int)
    >('malloc');
final void Function(ffi.Pointer<ffi.Void>) _free = ffi.DynamicLibrary.process()
    .lookupFunction<
      ffi.Void Function(ffi.Pointer<ffi.Void>),
      void Function(ffi.Pointer<ffi.Void>)
    >('free');

class FfiGrabberNativeApi implements GrabberNativeApi {
  FfiGrabberNativeApi({List<String>? candidates})
    : _candidates = candidates ?? libraryCandidates(Platform.environment);

  final List<String> _candidates;
  int Function(int)? _status;
  int Function(int, ffi.Pointer<ffi.Uint8>, int)? _lastError;
  String? error;

  ffi.DynamicLibrary _open() {
    Object? last;
    for (final path in _candidates) {
      try {
        return ffi.DynamicLibrary.open(path);
      } on ArgumentError catch (e) {
        last = e;
      }
    }
    throw StateError('${_candidates.join(', ')}: $last');
  }

  @override
  bool register() {
    try {
      final lib = _open();
      lib.lookupFunction<ffi.Int32 Function(), int Function()>('vg_register')();
      _status = lib
          .lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>(
            'vg_status',
          );
      if (lib.providesSymbol('vg_last_error')) {
        _lastError = lib
            .lookupFunction<
              ffi.Int32 Function(ffi.Int32, ffi.Pointer<ffi.Uint8>, ffi.Int32),
              int Function(int, ffi.Pointer<ffi.Uint8>, int)
            >('vg_last_error');
      }
      return true;
    } on Object catch (e) {
      error = '$e';
      debugPrint('[video_grabber] $error');
      return false;
    }
  }

  @override
  int status(int viewId) => _status?.call(viewId) ?? -1;

  @override
  String? lastError(int viewId) {
    final read = _lastError;
    if (read == null) return null;
    const size = 256;
    final buf = _malloc(size).cast<ffi.Uint8>();
    if (buf == ffi.nullptr) return null;
    try {
      final n = read(viewId, buf, size);
      if (n <= 0) return null;
      final bytes = buf.asTypedList(n < size ? n : size - 1);
      return utf8.decode(bytes, allowMalformed: true);
    } finally {
      _free(buf.cast());
    }
  }
}

/// Picture source backed by the native platform view. The state comes from
/// the capture in the native part and is polled.
class NativeGrabberSource implements GrabberSource {
  NativeGrabberSource({
    this.config = const GrabberConfig(),
    GrabberNativeApi? api,
    this.pollInterval = const Duration(milliseconds: 250),
  }) : api = api ?? FfiGrabberNativeApi();

  /// Applies to the view created on the first build. For other values create
  /// a new source (e.g. with ValueKey(config) on the widget).
  final GrabberConfig config;
  final GrabberNativeApi api;
  final Duration pollInterval;

  final ValueNotifier<GrabberState> _state = ValueNotifier(
    const GrabberState(GrabberStatus.connecting),
  );
  bool _registered = false;
  bool _disposed = false;
  int? _viewId;
  Timer? _timer;

  void _set(GrabberState next) {
    if (!_disposed && next != _state.value) _state.value = next;
  }

  @override
  ValueListenable<GrabberState> get state => _state;

  @override
  Future<void> start() async {
    _registered = _registered || api.register();
    if (!_registered) {
      _state.value = const GrabberState(
        GrabberStatus.error,
        error: 'library video_grabber_view not loaded',
      );
      return;
    }
    _timer ??= Timer.periodic(pollInterval, (_) => poll());
  }

  /// Polls the native state. Public for the tests.
  @visibleForTesting
  void poll() {
    final id = _viewId;
    if (id == null || _disposed) return;
    final raw = api.status(id);
    if (raw == -1) {
      // The view existed (attach) and is gone: its last state, possibly
      // playing, must not stay on screen (#6).
      _set(const GrabberState(GrabberStatus.error, error: 'view gone'));
      return;
    }
    if (raw < 0 || raw >= GrabberStatus.values.length) return;
    final status = GrabberStatus.values[raw];
    final failed =
        status == GrabberStatus.error || status == GrabberStatus.deviceMissing;
    // The reason reaches the UI (#6): EBUSY, EACCES and "no dumb buffers"
    // looked the same before.
    _set(GrabberState(status, error: failed ? api.lastError(id) : null));
  }

  /// Called by the view once the native part has created it.
  @visibleForTesting
  void attach(int viewId) {
    if (_disposed) return;
    _viewId = viewId;
    poll();
  }

  /// Called by the view when the native part could not create it.
  @visibleForTesting
  void creationFailed(Object error) {
    debugPrint('[video_grabber] view not created: $error');
    _set(GrabberState(GrabberStatus.error, error: 'view not created: $error'));
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
  }

  @override
  Widget buildPicture(BuildContext context) {
    if (!_registered) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        return PlatformViewLink(
          viewType: grabberViewType,
          surfaceFactory: (context, controller) => PlatformViewSurface(
            controller: controller,
            hitTestBehavior: PlatformViewHitTestBehavior.transparent,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
          ),
          onCreatePlatformView: (params) {
            final controller = _GrabberViewController(
              id: params.id,
              params: config.encode(),
              width: constraints.maxWidth * dpr,
              height: constraints.maxHeight * dpr,
            );
            unawaited(
              controller.create().then(
                (_) {
                  // Disposed while create was on its way: the controller
                  // sends dispose itself, nothing to attach (#5).
                  if (controller.disposed) return;
                  params.onPlatformViewCreated(params.id);
                  attach(params.id);
                },
                // Before, the error was unhandled and "connecting" stayed
                // for good (#6).
                onError: (Object e) {
                  if (!controller.disposed) creationFailed(e);
                },
              ),
            );
            return controller;
          },
        );
      },
    );
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await stop();
    _state.dispose();
  }
}

/// Creates the view over the flutter/platform_views channel, like pv_bench in
/// ivi-homescreen (test/integration/pv_bench/lib/main.dart).
class _GrabberViewController extends PlatformViewController {
  _GrabberViewController({
    required this.id,
    required this.params,
    required this.width,
    required this.height,
  });

  final int id;
  final Uint8List params;
  final double width;
  final double height;
  bool _created = false;
  bool _disposedFlag = false;
  Future<void>? _creation;

  /// Whether [dispose] was called (also while create was on its way).
  bool get disposed => _disposedFlag;

  @override
  int get viewId => id;

  @override
  bool get awaitingCreation => !_created;

  @override
  Future<void> create({Size? size, Offset? position}) =>
      _creation ??= _createOnce();

  Future<void> _createOnce() async {
    await SystemChannels.platform_views.invokeMethod<void>('create', {
      'id': id,
      'viewType': grabberViewType,
      'direction': 0,
      'width': width,
      'height': height,
      'params': params,
    });
    _created = true;
  }

  @override
  Future<void> dispatchPointerEvent(PointerEvent event) async {}

  @override
  Future<void> clearFocus() async {}

  /// Also while create is still on its way: the native view exists once it
  /// returns, and would otherwise keep the device open and streaming, so
  /// every later view got EBUSY until the app restarted (#5).
  @override
  Future<void> dispose() async {
    if (_disposedFlag) return;
    _disposedFlag = true;
    final creation = _creation;
    if (creation == null) return;
    try {
      await creation;
    } on Object {
      return; // never created
    }
    if (!_created) return;
    await SystemChannels.platform_views.invokeMethod<void>('dispose', {
      'id': id,
    });
  }
}
