// The project schedule: the planned plates for each printer, kept in schedule.json and
// editable in the app. Imported from "Print Queue.xlsx" the first time (or on request).
import 'dart:convert';

import 'queue.dart';
import 'storage.dart';

class PlanItem {
  PlanItem(this.printer, this.file, this.plate, this.contents, this.hours, [this.override = '']);
  String printer, file, contents;
  int plate;
  double hours;

  /// '' = follow the printers; otherwise waiting | printing | done | failed (set by you)
  String override;

  Map<String, dynamic> toJson() => {
        'printer': printer, 'file': file, 'plate': plate, 'contents': contents,
        'hours': hours, if (override.isNotEmpty) 'override': override,
      };

  static PlanItem fromJson(Map d) => PlanItem('${d['printer']}', '${d['file']}', (d['plate'] as num).round(),
      '${d['contents'] ?? ''}', (d['hours'] as num).toDouble(), '${d['override'] ?? ''}');
}

class ScheduleStore {
  final List<PlanItem> items = [];
  double swapMinutes = 15;
  String source = '';
  DateTime? _stamp; // when schedule.json was last read or written by this app

  DateTime? _fileTime() {
    try {
      final f = Paths.file('schedule.json');
      return f.existsSync() ? f.lastModifiedSync() : null;
    } catch (_) {
      return null;
    }
  }

  /// Reloads if schedule.json was changed outside the app. Returns true if it reloaded.
  bool reloadIfChanged(QueueFile excel) {
    final t = _fileTime();
    if (t == null || _stamp == null || t == _stamp) return false;
    load(excel);
    return true;
  }

  void load(QueueFile excel) {
    final f = Paths.file('schedule.json');
    try {
      if (f.existsSync()) {
        final d = jsonDecode(f.readAsStringSync()) as Map;
        items
          ..clear()
          ..addAll([for (final x in d['items'] as List) PlanItem.fromJson(x as Map)]);
        swapMinutes = (d['swap_minutes'] as num?)?.toDouble() ?? 15;
        source = '${d['source'] ?? ''}';
        _stamp = _fileTime();
        return;
      }
    } catch (_) {}
    importExcel(excel); // first run
  }

  /// Replace the schedule with what's in Print Queue.xlsx. Returns an error, or null.
  String? importExcel(QueueFile excel) {
    final r = excel.readItems();
    if (r == null) return excel.error;
    items
      ..clear()
      ..addAll(r.$1);
    swapMinutes = r.$2;
    source = excel.path;
    save();
    return null;
  }

  Map<String, dynamic> toJson() => {
        'swap_minutes': swapMinutes,
        'source': source,
        'items': [for (final i in items) i.toJson()],
      };

  /// Takes a schedule from the boss (follower: shown, not saved; boss: saved).
  void applyJson(Map d, {required bool persist}) {
    items
      ..clear()
      ..addAll([for (final x in d['items'] as List) PlanItem.fromJson(x as Map)]);
    swapMinutes = (d['swap_minutes'] as num?)?.toDouble() ?? swapMinutes;
    source = '${d['source'] ?? source}';
    if (persist) save();
  }

  void save() {
    Paths.dir.createSync(recursive: true);
    final tmp = Paths.file('schedule.json.tmp')
      ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
        'swap_minutes': swapMinutes,
        'source': source,
        'items': [for (final i in items) i.toJson()],
      }));
    tmp.renameSync(Paths.file('schedule.json').path);
    _stamp = _fileTime();
  }
}
