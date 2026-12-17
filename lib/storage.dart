// Where the app keeps its files, and the saved printers and settings.
import 'dart:convert';
import 'dart:io';

class Paths {
  static String get _sep => Platform.pathSeparator;
  static String get appData =>
      Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? Directory.current.path;

  /// This app's own folder: %APPDATA%\Printer Display App
  static Directory get dir => Directory('$appData${_sep}Printer Display App');

  /// The old Printer Display's folder, used to import printers, the queue and the ntfy topic.
  static Directory get oldDir => Directory('$appData${_sep}Printer Display');

  static File file(String name) => File('${dir.path}$_sep$name');
  static File oldFile(String name) => File('${oldDir.path}$_sep$name');
}

class SavedPrinter {
  SavedPrinter(this.serial, this.name, this.model, this.ip, this.code);
  final String serial;
  String name, model, ip, code;

  Map<String, dynamic> toJson() => {'name': name, 'model': model, 'ip': ip, 'access_code': code};
}

/// Reads printers.json (this app's, or else the old display's). Accepts both the old flat
/// format and the version 2.0 format with a "printers" section.
List<SavedPrinter> loadPrinters() {
  for (final f in [Paths.file('printers.json'), Paths.oldFile('printers.json')]) {
    try {
      if (!f.existsSync()) continue;
      final d = jsonDecode(f.readAsStringSync());
      final Map printers = (d is Map && d['printers'] is Map) ? d['printers'] : d as Map;
      return [
        for (final e in printers.entries)
          if (e.value is Map)
            SavedPrinter(e.key.toString(), '${e.value['name'] ?? e.key}', '${e.value['model'] ?? ''}',
                '${e.value['ip'] ?? ''}', '${e.value['access_code'] ?? ''}')
      ];
    } catch (_) {
      // a damaged file: try the next one
    }
  }
  return [];
}

void savePrinters(Iterable<SavedPrinter> printers) {
  Paths.dir.createSync(recursive: true);
  final body = const JsonEncoder.withIndent('  ')
      .convert({'printers': {for (final p in printers) p.serial: p.toJson()}});
  final tmp = Paths.file('printers.json.tmp')..writeAsStringSync(body);
  tmp.renameSync(Paths.file('printers.json').path);
}

class Settings {
  String ntfyServer = 'https://ntfy.sh';
  String ntfyTopic = '';
  bool notifyEnabled = false;
  int stuckMinutes = 45;
  bool camerasFit = true; // all cameras fit the window (no scrolling)
  bool cameraSplit = false; // single-printer view: camera + status side by side
  double cameraBuffer = 2; // seconds of video buffered for X1/H2/X2 cameras
  bool cameraPrinterClock = false; // time frames by the printer's clock instead of arrival
  bool cameraSmooth = true; // even frame pacing
  String shareRole = 'off'; // off | boss | follow
  int sharePort = 8765;
  String shareKey = ''; // made the first time sharing is turned on
  String shareFolders = r'%USERPROFILE%\Documents;%USERPROFILE%\Downloads'; // where the boss looks for .3mf files
  String bossAddress = ''; // follower: the boss's address, e.g. 192.168.1.50

  static Settings load() {
    final s = Settings();
    try {
      final f = Paths.file('settings.json');
      if (f.existsSync()) {
        final d = jsonDecode(f.readAsStringSync()) as Map;
        s.ntfyServer = d['ntfy_server'] ?? s.ntfyServer;
        s.ntfyTopic = d['ntfy_topic'] ?? '';
        s.notifyEnabled = d['notify_enabled'] ?? false;
        s.stuckMinutes = (d['stuck_minutes'] ?? 45) as int;
        s.camerasFit = d['cameras_fit'] ?? true;
        s.cameraSplit = d['camera_split'] ?? false;
        s.cameraBuffer = ((d['camera_buffer'] ?? 2) as num).toDouble();
        s.cameraPrinterClock = d['camera_printer_clock'] ?? false;
        s.cameraSmooth = d['camera_smooth'] ?? true;
        s.shareRole = d['share_role'] ?? 'off';
        s.sharePort = (d['share_port'] ?? 8765) as int;
        s.shareKey = d['share_key'] ?? '';
        s.shareFolders = d['share_folders'] ?? s.shareFolders;
        s.bossAddress = d['boss_address'] ?? '';
        return s;
      }
      // first run: take the topic from the old display, but leave alerts off so they don't
      // arrive twice while the old display is still sending them
      final old = Paths.oldFile('notify.json');
      if (old.existsSync()) {
        final d = jsonDecode(old.readAsStringSync()) as Map;
        s.ntfyServer = d['ntfy_server'] ?? s.ntfyServer;
        s.ntfyTopic = d['ntfy_topic'] ?? '';
        s.stuckMinutes = (d['stuck_minutes'] ?? 45) as int;
      }
    } catch (_) {}
    return s;
  }

  void save() {
    Paths.dir.createSync(recursive: true);
    Paths.file('settings.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'ntfy_server': ntfyServer,
      'ntfy_topic': ntfyTopic,
      'notify_enabled': notifyEnabled,
      'stuck_minutes': stuckMinutes,
      'cameras_fit': camerasFit,
      'camera_split': cameraSplit,
      'camera_buffer': cameraBuffer,
      'camera_printer_clock': cameraPrinterClock,
      'camera_smooth': cameraSmooth,
      'share_role': shareRole,
      'share_port': sharePort,
      'share_key': shareKey,
      'share_folders': shareFolders,
      'boss_address': bossAddress,
    }));
  }
}

/// "Wed 3:41 PM"
String fmtTime(DateTime? t) {
  if (t == null) return '';
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '${days[t.weekday - 1]} $h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
}

String fmtDuration(double hours) {
  final m = (hours * 60).round();
  return '${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m';
}
