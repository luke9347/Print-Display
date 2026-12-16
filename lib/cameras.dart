// Cameras: the P1/A1 picture stream (port 6000) and RTSPS video for X1/H2/X2 (port 322).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'printer.dart';

abstract class Camera {
  String problem = 'Connecting to the camera';
  void start();
  void refresh();
  void dispose();
  Widget view();

  /// Only cameras on screen stream; one that's off screen stops after a short grace period,
  /// so the ones you're watching get the computer's full attention.
  bool _active = true;
  Timer? _idle;
  void setActive(bool v) {
    if (v == _active) return;
    _active = v;
    _idle?.cancel();
    if (v) {
      resume();
    } else {
      _idle = Timer(const Duration(seconds: 15), () {
        if (!_active) pause();
      });
    }
  }

  void pause();
  void resume();

  static Camera forPrinter(Printer p) => p.jpegCamera ? P1Camera(p) : RtspCamera(p);
}

/// P1 and A1: a plain series of JPEGs over an encrypted socket on port 6000.
class P1Camera extends Camera {
  P1Camera(this.p);
  final Printer p;
  final ValueNotifier<Uint8List?> frame = ValueNotifier(null);
  final ValueNotifier<String> status = ValueNotifier('Connecting to the camera');
  SecureSocket? _sock;
  bool _stopped = false;
  int _generation = 0;
  DateTime _lastFrame = DateTime.now();
  Timer? _watch;

  @override
  void start() {
    _stopped = false;
    _run();
    _watch ??= Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_stopped && _sock != null && DateTime.now().difference(_lastFrame).inSeconds > 20) refresh();
    });
  }

  @override
  void refresh() {
    _sock?.destroy();
    _sock = null;
    _run();
  }

  Future<void> _run() async {
    final gen = ++_generation;
    while (!_stopped && gen == _generation) {
      try {
        final s = await SecureSocket.connect(p.ip, 6000,
            onBadCertificate: (_) => true, timeout: const Duration(seconds: 10));
        if (gen != _generation) {
          s.destroy();
          return;
        }
        _sock = s;
        final auth = BytesBuilder();
        final head = ByteData(16)
          ..setUint32(0, 0x40, Endian.little)
          ..setUint32(4, 0x3000, Endian.little);
        auth.add(head.buffer.asUint8List());
        Uint8List pad(String v) => Uint8List(32)..setAll(0, utf8.encode(v).take(32));
        auth.add(pad('bblp'));
        auth.add(pad(p.code));
        s.add(auth.toBytes());
        _lastFrame = DateTime.now();
        var buf = Uint8List(0);
        await for (final chunk in s) {
          if (gen != _generation) break;
          final nb = Uint8List(buf.length + chunk.length)
            ..setAll(0, buf)
            ..setAll(buf.length, chunk);
          buf = nb;
          while (buf.length >= 16) {
            final size = ByteData.sublistView(buf, 0, 4).getUint32(0, Endian.little);
            if (size < 100 || size > 8000000) throw const FormatException('unexpected reply');
            if (buf.length < 16 + size) break;
            final jpeg = Uint8List.fromList(buf.sublist(16, 16 + size));
            buf = Uint8List.fromList(buf.sublist(16 + size));
            if (jpeg[0] == 0xFF && jpeg[1] == 0xD8) {
              frame.value = jpeg;
              _lastFrame = DateTime.now();
              status.value = '';
            }
          }
        }
        status.value = 'The printer closed the camera stream (check LAN liveview)';
      } catch (e) {
        status.value = 'No camera picture. Retrying.';
      }
      _sock?.destroy();
      _sock = null;
      if (!_stopped && gen == _generation) await Future.delayed(const Duration(seconds: 3));
    }
  }

  @override
  void pause() {
    _stopped = true;
    _generation++;
    _sock?.destroy();
    _sock = null;
  }

  @override
  void resume() {
    if (!_stopped) return;
    _stopped = false;
    _run();
  }

  @override
  void dispose() {
    _stopped = true;
    _generation++;
    _watch?.cancel();
    _idle?.cancel();
    _sock?.destroy();
  }

  // The P1/A1 camera sends about one picture a second: fade between them instead of jumping.
  @override
  Widget view() => Stack(fit: StackFit.expand, children: [
        ValueListenableBuilder<Uint8List?>(
          valueListenable: frame,
          builder: (_, f, __) => f == null
              ? const SizedBox()
              : AnimatedSwitcher(
                  duration: const Duration(milliseconds: 700),
                  layoutBuilder: (cur, prev) => Stack(fit: StackFit.expand, children: [...prev, if (cur != null) cur]),
                  child: Image.memory(f,
                      key: ValueKey(identityHashCode(f)), gaplessPlayback: true, fit: BoxFit.contain),
                ),
        ),
        ValueListenableBuilder<String>(
          valueListenable: status,
          builder: (_, s, __) => s.isEmpty || frame.value != null && s.startsWith('Connecting')
              ? const SizedBox()
              : Center(child: Text(s, style: const TextStyle(color: Colors.white70))),
        ),
      ]);
}

/// X1, H2 and X2 series: RTSPS video on port 322, played with libmpv (media_kit).
class RtspCamera extends Camera {
  RtspCamera(this.p);

  /// Set from Settings (see AppState.applyCameraSettings).
  static double bufferSecs = 2;
  static bool printerClock = false;
  static bool smoothMotion = true;

  final Printer p;
  late final Player player = Player(configuration: const PlayerConfiguration(muted: true, bufferSize: 8 * 1024 * 1024));
  late final VideoController controller = VideoController(player);
  final ValueNotifier<String> status = ValueNotifier('Connecting to the camera');
  Duration _lastPos = Duration.zero;
  DateTime _lastMove = DateTime.now();
  Timer? _watch;
  final List<StreamSubscription> _subs = [];
  bool _opened = false;

  @override
  void start() {
    _subs.add(player.stream.position.listen((pos) {
      if (pos != _lastPos) {
        _lastPos = pos;
        _lastMove = DateTime.now();
        if (status.value.isNotEmpty) status.value = '';
      }
    }));
    _subs.add(player.stream.error.listen((e) {
      status.value = 'No camera picture. Retrying.';
    }));
    _open();
    // the printer can stop sending without closing the connection: reopen after 20 s still
    _watch = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_opened && _active && DateTime.now().difference(_lastMove).inSeconds > 20) refresh();
    });
  }

  Future<void> _open() async {
    _opened = false;
    final np = player.platform;
    if (np is NativePlayer) {
      // Bambu printers use self-signed certificates. A buffer evens out gaps in the stream (the
      // picture runs that far behind live). Frames are timed by arrival or by the printer's own
      // clock (Settings). If the buffer ever runs dry, refill it fully before playing again, so a
      // Wi-Fi hiccup gives one short pause instead of repeated stutters.
      final b = bufferSecs.toStringAsFixed(1);
      await np.setProperty('tls-verify', 'no');
      await np.setProperty('rtsp-transport', 'tcp');
      await np.setProperty('demuxer-lavf-o', printerClock ? 'fflags=+genpts' : 'use_wallclock_as_timestamps=1');
      await np.setProperty('cache', 'yes');
      await np.setProperty('cache-secs', b);
      await np.setProperty('demuxer-readahead-secs', b);
      await np.setProperty('cache-pause-wait', b);
      await np.setProperty('hwdec', 'auto-safe');
      await np.setProperty('framedrop', 'vo');
      // even frame pacing: show each frame on the screen refresh closest to when it's due
      await np.setProperty('video-sync', smoothMotion ? 'display-resample' : 'audio');
      await np.setProperty('interpolation', smoothMotion ? 'yes' : 'no');
      await np.setProperty('tscale', 'oversample');
      await np.setProperty('network-timeout', '10');
    }
    _lastMove = DateTime.now();
    await player.open(Media(p.rtspUrl), play: true);
    _opened = true;
  }

  @override
  void refresh() {
    status.value = 'Reconnecting to the camera';
    _open();
  }

  @override
  void pause() {
    _opened = false;
    player.stop();
  }

  @override
  void resume() {
    status.value = 'Connecting to the camera';
    _open();
  }

  @override
  void dispose() {
    _idle?.cancel();
    _watch?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    player.dispose();
  }

  @override
  Widget view() => Stack(fit: StackFit.expand, children: [
        Video(controller: controller, controls: NoVideoControls, fit: BoxFit.contain, fill: Colors.black),
        ValueListenableBuilder<String>(
          valueListenable: status,
          builder: (_, s, __) => s.isEmpty
              ? const SizedBox()
              : Center(child: Text(s, style: const TextStyle(color: Colors.white70))),
        ),
      ]);
}
