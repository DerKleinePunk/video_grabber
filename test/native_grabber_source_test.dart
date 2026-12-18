import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_grabber/src/grabber_source.dart';
import 'package:video_grabber/src/native_grabber_source.dart';

class FakeApi implements GrabberNativeApi {
  FakeApi({this.loads = true});
  final bool loads;
  int registers = 0;
  final Map<int, int> statuses = {};

  @override
  bool register() {
    registers++;
    return loads;
  }

  @override
  int status(int viewId) => statuses[viewId] ?? -1;

  final Map<int, String> errors = {};
  @override
  String? lastError(int viewId) => errors[viewId];
}

void main() {
  test('missing library is reported as an error', () async {
    final source = NativeGrabberSource(api: FakeApi(loads: false));
    await source.start();
    expect(source.state.value.status, GrabberStatus.error);
    expect(source.state.value.error, contains('video_grabber_view'));
    await source.dispose();
  });

  test('takes the native state of the created view', () async {
    final api = FakeApi();
    final source = NativeGrabberSource(api: api);
    await source.start();
    expect(api.registers, 1);
    expect(source.state.value.status, GrabberStatus.connecting);

    api.statuses[7] = 2;
    source.attach(7);
    expect(source.state.value.status, GrabberStatus.noSignal);

    api.statuses[7] = 1;
    source.poll();
    expect(source.state.value.status, GrabberStatus.playing);

    api.statuses[7] = 3;
    source.poll();
    expect(source.state.value.status, GrabberStatus.deviceMissing);

    // #6: the reason of an error reaches the UI.
    api
      ..statuses[7] = 4
      ..errors[7] = 'Device or resource busy';
    source.poll();
    expect(source.state.value.status, GrabberStatus.error);
    expect(source.state.value.error, 'Device or resource busy');
    await source.dispose();
  });

  test('unknown values change nothing, a vanished view is an error', () async {
    final api = FakeApi();
    final source = NativeGrabberSource(api: api);
    await source.start();
    source.poll(); // no view yet
    expect(source.state.value.status, GrabberStatus.connecting);
    api.statuses[1] = 99;
    source.attach(1);
    expect(source.state.value.status, GrabberStatus.connecting);
    api.statuses[1] = 1;
    source.poll();
    expect(source.state.value.status, GrabberStatus.playing);
    // #6: the view is gone; its last state (playing) must not stay.
    api.statuses.remove(1);
    source.poll();
    expect(source.state.value.status, GrabberStatus.error);
    expect(source.state.value.error, 'view gone');
    await source.dispose();
  });

  test('polls regularly and stops after stop()', () async {
    final api = FakeApi();
    final source = NativeGrabberSource(
      api: api,
      pollInterval: const Duration(milliseconds: 10),
    );
    await source.start();
    api.statuses[3] = 0;
    source.attach(3);
    api.statuses[3] = 1;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(source.state.value.status, GrabberStatus.playing);

    await source.stop();
    api.statuses[3] = 2;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(source.state.value.status, GrabberStatus.playing);
    await source.dispose();
  });

  test('library: VG_LIBRARY first, then LD_LIBRARY_PATH, then lib/', () {
    expect(libraryCandidates({'VG_LIBRARY': '/x/y.so'}), [
      '/x/y.so',
      'libvideo_grabber_view.so',
      'lib/libvideo_grabber_view.so',
    ]);
    expect(libraryCandidates({}), [
      'libvideo_grabber_view.so',
      'lib/libvideo_grabber_view.so',
    ]);
  });

  test('order of the states matches native/src/status.h', () {
    expect(GrabberStatus.values.map((s) => s.name).toList(), [
      'connecting',
      'playing',
      'noSignal',
      'deviceMissing',
      'error',
    ]);
  });

  group('platform view creation', () {
    late List<String> calls;
    late Completer<void> created;
    late bool failCreate;

    setUp(() {
      calls = [];
      created = Completer<void>();
      failCreate = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform_views, (c) async {
            calls.add(c.method);
            if (c.method == 'create') {
              await created.future;
              if (failCreate) {
                throw PlatformException(code: 'error', message: 'no gbm');
              }
            }
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform_views, null);
    });

    Future<NativeGrabberSource> show(WidgetTester tester, FakeApi api) async {
      final source = NativeGrabberSource(api: api);
      await source.start();
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: source.buildPicture)),
      );
      await tester.pump();
      return source;
    }

    testWidgets('left before create returned: dispose follows (#5)', (
      tester,
    ) async {
      final api = FakeApi()..statuses[0] = 1;
      final source = await show(tester, api);
      expect(calls, ['create']);

      // Reverse gear only passed through: the page goes at once.
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await source.dispose();
      expect(calls, ['create'], reason: 'nothing to dispose yet');

      created.complete();
      // The channel answers outside the test's fake time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(calls, ['create', 'dispose']);
    });

    testWidgets('a failed create is an error, not connecting (#6)', (
      tester,
    ) async {
      final source = await show(tester, FakeApi());
      failCreate = true;
      created.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(source.state.value.status, GrabberStatus.error);
      expect(source.state.value.error, contains('no gbm'));
      await tester.pumpWidget(const SizedBox());
      await source.dispose();
    });
  });
}
