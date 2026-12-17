// Everything the screens show: printers, cameras, found printers, queue, settings.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'cameras.dart';
import 'discovery.dart';
import 'layers.dart';
import 'notify.dart';
import 'printer.dart';
import 'printing.dart';
import 'queue.dart';
import 'schedule.dart';
import 'share.dart';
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

  // ---- sharing the schedule (boss / follower)
  final FileIndex fileIndex = FileIndex();
  ShareServer? shareServer;
  ShareClient? shareClient;
  bool _pendingPush = false;
  DateTime _lastHistoryPull = DateTime(2000), _lastFilesPull = DateTime(2000);
  bool get isFollower => shareClient != null;
  File get bossHistoryFile => Paths.file('boss-history.csv');
  String get shareStatus => shareServer?.status ?? shareClient?.status ?? '';

  /// The .3mf files this computer can see for the schedule (its own, or the boss's).
  List<FileEntry> get scheduleFiles => shareClient?.files ?? fileIndex.files;
  late final Discovery _discovery = Discovery(_onFound);
  Timer? _tick, _notifyTick, _updateTick;

  Future<void> start() async {
    applyCameraSettings(reconnect: false);
    layers.load();
    schedule.load(queueFile);
    await applySharing();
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
    if (isFollower) {
      _pendingPush = true;
      _pushToBoss();
    } else {
      schedule.save();
    }
    _refreshQueue();
  }

  Future<void> _pushToBoss() async {
    final c = shareClient;
    if (c == null) return;
    try {
      await c.putSchedule(schedule.toJson());
      _pendingPush = false;
      c.status = 'Following the boss at ${c.base.host} · change sent';
    } catch (e) {
      c.status = "Couldn't send your change to the boss yet ($e). Will retry.";
    }
    notifyListeners();
  }

  /// Starts/stops the boss server or the follower link to match Settings.
  Future<void> applySharing() async {
    await shareServer?.stop();
    shareServer = null;
    shareClient = null;
    final st = settings;
    if (st.shareRole == 'boss') {
      if (st.shareKey.isEmpty) {
        st.shareKey = newShareKey();
        st.save();
      }
      fileIndex.scan(st.shareFolders, force: true);
      shareServer = ShareServer(
        key: st.shareKey,
        getSchedule: () => schedule.toJson(),
        putSchedule: (d) {
          schedule.applyJson(d, persist: true);
          _refreshQueue();
        },
        historyFile: () => layers.historyFile,
        fileList: () {
          fileIndex.scan(settings.shareFolders);
          return fileIndex.files;
        },
      );
      await shareServer!.start(st.sharePort);
    } else if (st.shareRole == 'follow' && st.bossAddress.trim().isNotEmpty) {
      shareClient = ShareClient(st.bossAddress.trim(), st.shareKey.trim());
      // show the last copy from the boss straight away, until it answers
      try {
        final f = Paths.file('boss-schedule.json');
        if (f.existsSync()) schedule.applyJson(jsonDecode(f.readAsStringSync()) as Map, persist: false);
      } catch (_) {}
      _pullFromBoss();
    } else {
      fileIndex.scan(st.shareFolders, force: true);
      schedule.load(queueFile); // back to this computer's own schedule
    }
    _refreshQueue();
  }

  bool _pulling = false;
  Future<void> _pullFromBoss() async {
    final c = shareClient;
    if (c == null || _pulling) return;
    _pulling = true;
    try {
      if (_pendingPush) await _pushToBoss();
      if (!_pendingPush) {
        final d = await c.getSchedule();
        if (d != null && identical(c, shareClient)) {
          schedule.applyJson(d, persist: false);
          Paths.file('boss-schedule.json').writeAsStringSync(jsonEncode(d));
        }
      }
      if (DateTime.now().difference(_lastHistoryPull).inSeconds >= 20) {
        bossHistoryFile.writeAsStringSync(await c.getHistory());
        _lastHistoryPull = DateTime.now();
      }
      if (DateTime.now().difference(_lastFilesPull).inSeconds >= 60) {
        await c.refreshFiles();
        _lastFilesPull = DateTime.now();
      }
      c
        ..connected = true
        ..status = _pendingPush ? c.status : 'Following the boss at ${c.base.host}';
    } catch (e) {
      c
        ..connected = false
        ..status = "Can't reach the boss at ${c.base.host} ($e). Showing the last copy.";
    } finally {
      _pulling = false;
    }
  }

  /// Opens a row's .3mf: straight from disk on the boss, downloaded first on the follower.
  Future<String> openScheduleFile(FileEntry f) async {
    try {
      if (shareClient != null) {
        final path = await shareClient!.download(f.name);
        await openWithDefaultApp(path);
        return 'Downloaded to $path';
      }
      await openWithDefaultApp(f.path);
      return 'Opened ${f.name}';
    } catch (e) {
      return "Couldn't open ${f.name}: $e";
    }
  }

  String? reimportSchedule() {
    final err = schedule.importExcel(queueFile);
    if (err == null && isFollower) {
      _pendingPush = true;
      _pushToBoss();
    }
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
    if (isFollower) {
      _pullFromBoss();
    } else {
      schedule.reloadIfChanged(queueFile); // picks up edits made to schedule.json outside the app
      fileIndex.scan(settings.shareFolders);
    }
    try {
      queue = queueStatus(schedule, history, layers, printers,
          stuckMinutes: settings.stuckMinutes,
          historyFile: isFollower && bossHistoryFile.existsSync() ? bossHistoryFile : null);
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
