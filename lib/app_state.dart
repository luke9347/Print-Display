// Everything the screens show: printers, cameras, found printers, queue, settings.
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'cameras.dart';
import 'discovery.dart';
import 'layers.dart';
import 'notify.dart';
import 'printer.dart';
import 'printing.dart';
import 'queue.dart';
import 'schedule.dart';
import 'storage.dart';
import 'updater.dart';

class AppState extends ChangeNotifier {
  final List<Printer> printers = [];
  final Map<String, Camera> cameras = {};
  final Map<String, Found> found = {};
  final Settings settings = Settings.load();
  final LayerLog layers = LayerLog();
  final QueueFile queueFile = QueueFile();
  final ScheduleStore schedule = ScheduleStore();
  final History history = History();
  final Notifier notifier = Notifier();
  QueueResult queue = QueueResult();
  List<NowRow> now = [];
  List<RecentRow> recent = [];
  UpdateInfo? update;
  String updateStatus = '';
  double? updateProgress;
  bool justUpdated = false;
  late final Discovery _discovery = Discovery(_onFound);
  Timer? _tick, _notifyTick, _updateTick;

  Future<void> start() async {
    applyCameraSettings(reconnect: false);
    layers.load();
    schedule.load(queueFile);
    for (final s in loadPrinters()) {
      _add(Printer(serial: s.serial, name: s.name, model: s.model, ip: s.ip, code: s.code), save: false);
    }
    if (printers.isNotEmpty) _save(); // keeps an own copy after importing from the old display
    await _discovery.start();
    _refreshQueue();
    _tick = Timer.periodic(const Duration(seconds: 5), (_) => _refreshQueue());
    _notifyTick = Timer.periodic(const Duration(seconds: 20), (_) {
      notifier.check(settings, printers, layers, queue);
    });
    await checkUpdate();
    if (justUpdated && update == null) {
      updateStatus = 'Updated to build $buildNumber';
      notifyListeners();
    }
    _updateTick = Timer.periodic(const Duration(hours: 6), (_) => checkUpdate());
  }

  // ---------------------------------------------------------------- updates

  Future<void> checkUpdate({bool manual = false}) async {
    if (buildNumber == 0) {
      updateStatus = 'Development build: updates are off';
      notifyListeners();
      return;
    }
    if (manual) {
      updateStatus = 'Checking\u2026';
      notifyListeners();
    }
    try {
      update = await checkForUpdate();
      updateStatus = update == null ? 'Up to date (build $buildNumber)' : 'Build ${update!.build} is available';
    } catch (e) {
      updateStatus = "Couldn't check for updates: $e";
    }
    notifyListeners();
  }

  Future<void> installUpdate() async {
    final u = update;
    if (u == null) return;
    if (!canUpdateInPlace()) {
      updateStatus = "Can't update here: move the app's folder out of Program Files (e.g. to Documents).";
      notifyListeners();
      return;
    }
    try {
      updateProgress = 0;
      updateStatus = 'Downloading build ${u.build}\u2026';
      notifyListeners();
      await downloadAndInstall(u, (f) {
        updateProgress = f;
        notifyListeners();
      });
    } catch (e) {
      updateProgress = null;
      updateStatus = 'Update failed: $e';
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------- schedule edits

  void saveSchedule() {
    schedule.save();
    _refreshQueue();
  }

  String? reimportSchedule() {
    final err = schedule.importExcel(queueFile);
    _refreshQueue();
    return err;
  }

  void _add(Printer p, {bool save = true}) {
    printers.add(p);
    p.addListener(() {
      layers.update(p.serial, p.name, p.rawState, '${p.data['subtask_name'] ?? ''}', p.layer, p.layers,
          p.data['mc_percent'] is num ? (p.data['mc_percent'] as num).round() : null);
      notifyListeners();
    });
    p.start();
    cameras[p.serial] = Camera.forPrinter(p)..start();
    if (save) _save();
  }

  void _save() => savePrinters(printers.map((p) => SavedPrinter(p.serial, p.name, p.model, p.ip, p.code)));

  void _onFound(Found f) {
    final known = found[f.serial];
    found[f.serial] = f;
    for (final p in printers) {
      if (p.serial == f.serial && p.ip != f.ip) {
        p.update(newIp: f.ip); // the router gave it a new address
        _save();
      }
    }
    if (known == null) notifyListeners();
  }

  List<Found> get notAdded => found.values.where((f) => !printers.any((p) => p.serial == f.serial)).toList();

  void _refreshQueue() {
    schedule.reloadIfChanged(queueFile); // picks up edits made to schedule.json outside the app
    try {
      queue = queueStatus(schedule, history, layers, printers, stuckMinutes: settings.stuckMinutes);
    } catch (e) {
      queue = QueueResult()..error = 'Schedule error: $e';
    }
    try {
      now = printingNow(printers, layers, history, settings.stuckMinutes);
      recent = recentJobs(history);
    } catch (_) {}
    notifyListeners();
  }

  /// Add a found (or typed-in) printer after checking its access code.
  Future<String> addPrinter(String serial, String ip, String model, String name, String code) async {
    final r = await checkCode(ip, serial, code);
    if (r != 'ok') return r;
    var n = name.trim().isEmpty ? (modelNames[model] ?? serial) : name.trim();
    if (printers.any((p) => p.name == n)) n = '$n ${serial.substring(serial.length - 4)}';
    _add(Printer(serial: serial, name: n, model: model, ip: ip, code: code));
    notifyListeners();
    return 'ok';
  }

  Future<String> changeCode(Printer p, String code) async {
    final r = await checkCode(p.ip, p.serial, code);
    if (r == 'ok') {
      p.update(newCode: code);
      _save();
    }
    return r;
  }

  void rename(Printer p, String name) {
    if (name.trim().isEmpty) return;
    p.name = name.trim();
    _save();
    notifyListeners();
  }

  void remove(Printer p) {
    p.stop();
    cameras.remove(p.serial)?.dispose();
    printers.remove(p);
    _save();
    notifyListeners();
  }

  /// Which cameras are on screen right now (the rest pause after a few seconds).
  void setVisibleCameras(Set<String> serials) {
    cameras.forEach((serial, cam) => cam.setActive(serials.contains(serial)));
  }

  /// Pushes the camera settings to the X1/H2/X2 cameras and reconnects them.
  void applyCameraSettings({bool reconnect = true}) {
    RtspCamera.bufferSecs = settings.cameraBuffer;
    RtspCamera.printerClock = settings.cameraPrinterClock;
    RtspCamera.smoothMotion = settings.cameraSmooth;
    if (reconnect) {
      for (final c in cameras.values) {
        if (c is RtspCamera) c.refresh();
      }
    }
  }

  void saveSettings() {
    settings.save();
    notifyListeners();
  }

  @override
  void dispose() {
    _tick?.cancel();
    _notifyTick?.cancel();
    _updateTick?.cancel();
    _discovery.stop();
    for (final p in printers) {
      p.stop();
    }
    for (final c in cameras.values) {
      c.dispose();
    }
    super.dispose();
  }
}
