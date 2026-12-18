import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'video_grabber.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // VG_TEST_PATTERN=1 shows colour bars instead of the grabber (to check the
  // build and start-up without a device).
  final GrabberSource source = Platform.environment['VG_TEST_PATTERN'] != null
      ? TestPatternSource()
      : NativeGrabberSource();
  // VG_SWITCH_TEST=<n> removes and re-creates the view n times, faster than
  // the shell answers create (a page left at once, e.g. reverse gear only
  // passed through), then keeps it. Each round gets a new source, as a host
  // page does. Afterwards the picture must come up, not EBUSY.
  final rounds = int.tryParse(Platform.environment['VG_SWITCH_TEST'] ?? '');
  if (rounds != null && rounds > 0 && source is NativeGrabberSource) {
    runApp(SwitchTestApp(rounds: rounds));
    return;
  }
  runApp(VideoGrabberApp(source: source));
}

/// The switch test of VG_SWITCH_TEST; logs every state of the last view.
class SwitchTestApp extends StatefulWidget {
  const SwitchTestApp({super.key, required this.rounds});

  final int rounds;

  @override
  State<SwitchTestApp> createState() => _SwitchTestAppState();
}

class _SwitchTestAppState extends State<SwitchTestApp> {
  int _round = 0;
  bool _shown = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 20), (t) {
      setState(() {
        _shown = !_shown;
        if (_shown) _round++;
      });
      if (_round >= widget.rounds && _shown) {
        t.cancel();
        debugPrint('[video_grabber] switch test: ${widget.rounds} rounds');
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Colors.black,
        body: _shown
            ? _CameraPage(key: ValueKey(_round))
            : const SizedBox.expand(),
      ),
    );
  }
}

class _CameraPage extends StatefulWidget {
  const _CameraPage({super.key});

  @override
  State<_CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<_CameraPage> {
  final source = NativeGrabberSource();

  @override
  void initState() {
    super.initState();
    source.state.addListener(_log);
    unawaited(source.start());
  }

  void _log() {
    final s = source.state.value;
    debugPrint('[video_grabber] state ${s.status.name} ${s.error ?? ''}');
  }

  @override
  void dispose() {
    source.state.removeListener(_log);
    unawaited(source.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GrabberView(source: source);
}

class VideoGrabberApp extends StatefulWidget {
  const VideoGrabberApp({super.key, required this.source});

  final GrabberSource source;

  @override
  State<VideoGrabberApp> createState() => _VideoGrabberAppState();
}

class _VideoGrabberAppState extends State<VideoGrabberApp> {
  @override
  void initState() {
    super.initState();
    widget.source.state.addListener(_log);
    unawaited(widget.source.start());
  }

  // Every state change in the log, with the reason of an error.
  void _log() {
    final s = widget.source.state.value;
    debugPrint('[video_grabber] state ${s.status.name} ${s.error ?? ''}');
  }

  @override
  void dispose() {
    widget.source.state.removeListener(_log);
    unawaited(widget.source.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Video Grabber',
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Row(
          children: [
            Expanded(child: GrabberView(source: widget.source)),
            const SizedBox(width: 200, child: TouchProbe()),
          ],
        ),
      ),
    );
  }
}

/// Button next to the picture: shows whether touches beside the native
/// surface still reach Flutter.
class TouchProbe extends StatefulWidget {
  const TouchProbe({super.key});

  @override
  State<TouchProbe> createState() => _TouchProbeState();
}

class _TouchProbeState extends State<TouchProbe> {
  int _taps = 0;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilledButton(
            key: const ValueKey('touch-probe'),
            style: FilledButton.styleFrom(minimumSize: const Size(160, 96)),
            onPressed: () => setState(() => _taps++),
            child: const Text('Press me', style: TextStyle(fontSize: 22)),
          ),
          const SizedBox(height: 16),
          Text(
            'Touched: $_taps',
            key: const ValueKey('touch-count'),
            style: const TextStyle(color: Colors.white70, fontSize: 22),
          ),
        ],
      ),
    );
  }
}
