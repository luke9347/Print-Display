// The print queue: read from "Print Queue.xlsx" (sheet "Queue"), with live statuses and ETAs
// that learn from real start/finish times.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'layers.dart';
import 'printer.dart';
import 'schedule.dart';
import 'storage.dart';

class QueueItem {
  QueueItem(this.index, this.printer, this.file, this.plate, this.contents, this.hours, this.override);
  final int index; // position in the schedule
  final String printer, file, contents, override;
  final int plate;
  final double hours; // estimated print time

  // live
  String status = 'waiting'; // waiting | printing | done | failed | stuck | paused | interrupted
  String label = 'Waiting';
  int? percent, minutesLeft;
  String? on; // printer it's actually on
  String note = '';
  DateTime? started, finished, eta;
  double? took;
}

class Learned {
  Learned(this.factor, this.swapMinutes, this.samples, this.swapsSeen);
  final double factor, swapMinutes;
  final int samples, swapsSeen;
}

class QueueResult {
  List<QueueItem> items = [];
  Map<String, Learned> learned = {};
  DateTime? eta;
  String error = '';
  String file = '';
  Map<String, int> count = {};
}

/// Job/file name key: case, spaces and punctuation ignored, and a ".gcode" / ".3mf" from sliced files dropped.
String norm(String s) =>
    s.toLowerCase().replaceAll('.gcode', '').replaceAll('.3mf', '').replaceAll(RegExp(r'[^a-z0-9]'), '');

// ------------------------------------------------------------------ reading the Excel file

class QueueFile {
  File? _file;
  String error = '';

  File get file {
    final own = Paths.file('Print Queue.xlsx');
    if (own.existsSync()) return own;
    final old = Paths.oldFile('Print Queue.xlsx');
    return old.existsSync() ? old : own;
  }

  /// The plates and swap time in Print Queue.xlsx, or null (see [error]).
  (List<PlanItem>, double)? readItems() {
    final f = file;
    _file = f;
    if (!f.existsSync()) {
      error = 'No "Print Queue.xlsx" found in ${Paths.dir.path} or ${Paths.oldDir.path}';
      return null;
    }
    try {
      final r = _parse(f.readAsBytesSync());
      error = '';
      return r;
    } catch (e) {
      error = "Couldn't read the queue file: $e";
      return null;
    }
  }

  String get path => _file?.path ?? file.path;

  static Map<int, Map<String, dynamic>> _rows(List<int> bytes) {
    final zip = ZipDecoder().decodeBytes(bytes);
    String text(String name) {
      final f = zip.findFile(name);
      if (f == null) return '';
      return utf8.decode(f.content as List<int>, allowMalformed: true);
    }

    final shared = <String>[];
    final ss = text('xl/sharedStrings.xml');
    if (ss.isNotEmpty) {
      for (final si in XmlDocument.parse(ss).findAllElements('si')) {
        shared.add(si.findAllElements('t').map((t) => t.innerText).join());
      }
    }
    final wb = XmlDocument.parse(text('xl/workbook.xml'));
    final rels = {
      for (final r in XmlDocument.parse(text('xl/_rels/workbook.xml.rels')).findAllElements('Relationship'))
        r.getAttribute('Id'): r.getAttribute('Target')
    };
    String? target;
    for (final s in wb.findAllElements('sheet')) {
      final t = rels[s.getAttribute('r:id')];
      if (target == null || s.getAttribute('name') == 'Queue') target = t;
      if (s.getAttribute('name') == 'Queue') break;
    }
    var path = (target ?? 'worksheets/sheet1.xml').replaceFirst(RegExp(r'^/'), '');
    if (!path.startsWith('xl/')) path = 'xl/$path';
    final rows = <int, Map<String, dynamic>>{};
    for (final c in XmlDocument.parse(text(path)).findAllElements('c')) {
      final m = RegExp(r'^([A-Z]+)(\d+)$').firstMatch(c.getAttribute('r') ?? '');
      if (m == null) continue;
      final t = c.getAttribute('t');
      final v = c.getElement('v')?.innerText;
      dynamic val;
      if (t == 's' && v != null) {
        val = shared[int.parse(v)];
      } else if (t == 'inlineStr') {
        val = c.findAllElements('t').map((e) => e.innerText).join();
      } else if (v == null) {
        continue;
      } else if (t == 'str' || t == 'b' || t == 'e') {
        val = v;
      } else {
        val = double.tryParse(v) ?? v;
      }
      rows.putIfAbsent(int.parse(m.group(2)!), () => {})[m.group(1)!] = val;
    }
    return rows;
  }

  static (List<PlanItem>, double) _parse(List<int> bytes) {
    final rows = _rows(bytes);
    final keys = rows.keys.toList()..sort();
    int? head;
    var cols = <String, String>{};
    final items = <PlanItem>[];
    var swap = 15.0;
    for (final r in keys) {
      final cells = rows[r]!;
      final a = '${cells['A'] ?? ''}'.trim().toLowerCase();
      if (a.startsWith('swap time') && cells['B'] is double) swap = cells['B'];
      final names = <String, String>{
        for (final e in cells.entries)
          if (e.value is String) (e.value as String).trim().toLowerCase(): e.key
      };
      if (head == null && names.containsKey('printer') && names.containsKey('file') && names.containsKey('plate')) {
        head = r;
        cols = names;
      }
    }
    if (head == null) throw const FormatException('no header row with "Printer", "File" and "Plate"');
    for (final r in keys.where((k) => k > head!)) {
      final cells = rows[r]!;
      dynamic get(String n) => cells[cols[n] ?? '?'];
      final printer = '${get('printer') ?? ''}'.trim();
      final file = '${get('file') ?? ''}'.trim();
      if (printer.isEmpty || file.isEmpty) break;
      final plate = get('plate');
      final hours = get('print time');
      items.add(PlanItem(
          printer,
          file,
          plate is double ? plate.round() : int.tryParse('${plate ?? 1}') ?? 1,
          '${get('contents') ?? ''}',
          hours is double ? hours * 24 : 0)); // Excel times are fractions of a day
    }
    return (items, swap);
  }
}

// ------------------------------------------------------------------ print history

class _Run {
  _Run(this.printer, this.start);
  final String printer;
  final DateTime start;
  DateTime? ended, last;
  String state = '', layer = '', layers = '', time = '', jobName = '';
}

class History {
  int _sig = -1;
  Map<String, _Run> jobs = {};
  Map<String, List<_Run>> runs = {};

  static List<String> _csv(String line) {
    final out = <String>[];
    final b = StringBuffer();
    var q = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (q && i + 1 < line.length && line[i + 1] == '"') {
          b.write('"');
          i++;
        } else {
          q = !q;
        }
      } else if (ch == ',' && !q) {
        out.add(b.toString());
        b.clear();
      } else {
        b.write(ch);
      }
    }
    out.add(b.toString());
    return out;
  }

  void read(File f) {
    if (!f.existsSync()) return;
    final st = f.statSync();
    final sig = st.modified.millisecondsSinceEpoch ^ st.size;
    if (sig == _sig) return;
    _sig = sig;
    jobs = {};
    runs = {};
    final lines = f.readAsLinesSync();
    for (final line in lines.skip(1)) {
      final c = _csv(line);
      if (c.length < 7) continue;
      final t = DateTime.tryParse(c[0]);
      final k = norm(c[2]);
      if (t == null || k.isEmpty) continue;
      var j = jobs[k];
      final ends = c[3] == 'FINISH' || c[3] == 'FAILED';
      if (j == null || j.ended != null) {
        if (j != null && ends) continue; // repeated end line
        j = jobs[k] = _Run(c[1], t);
        runs.putIfAbsent(j.printer, () => []).add(j);
      }
      j
        ..last = t
        ..state = c[3]
        ..layer = c[4]
        ..layers = c[5]
        ..time = c[0]
        ..jobName = c[2];
      if (ends) j.ended = t;
    }
  }
}

// ------------------------------------------------------------------ live status + ETA

double _median(List<double> v) {
  v.sort();
  final n = v.length;
  return n.isOdd ? v[n ~/ 2] : (v[n ~/ 2 - 1] + v[n ~/ 2]) / 2;
}

QueueResult queueStatus(ScheduleStore plan, History hist, LayerLog layers, List<Printer> printers,
    {int stuckMinutes = 45, File? historyFile}) {
  final now = DateTime.now();
  hist.read(historyFile ?? layers.historyFile);
  final res = QueueResult()..file = plan.source;
  final byName = {for (final p in printers) p.name: p};

  for (var i = 0; i < plan.items.length; i++) {
    final it = plan.items[i];
    final r = QueueItem(i, it.printer, it.file, it.plate, it.contents, it.hours, it.override);
    final key = '${norm(it.file)}plate${it.plate}';
    final keys = {key, if (it.plate == 1) norm(it.file)};
    Printer? cur;
    for (final p in printers) {
      if (p.job.isNotEmpty && keys.contains(norm(p.job)) &&
          const {'printing', 'paused', 'done', 'failed'}.contains(p.state)) {
        cur = p;
        break;
      }
    }
    final h = hist.jobs[key] ?? (it.plate == 1 ? hist.jobs[norm(it.file)] : null);
    if (h != null) {
      r.started = h.start;
      if (h.ended != null) {
        r.finished = h.ended;
        r.took = h.ended!.difference(h.start).inSeconds / 3600;
      }
    }
    if (cur != null) {
      r.on = cur.name;
      final last = layers.last[cur.serial];
      switch (cur.state) {
        case 'printing':
          final stuck = last != null && keys.contains(norm(last.job)) &&
              now.difference(last.at).inMinutes > stuckMinutes;
          r
            ..status = stuck ? 'stuck' : 'printing'
            ..label = stuck ? 'Stuck? No new layer for ${now.difference(last.at).inMinutes} min' : cur.label
            ..percent = cur.percent
            ..minutesLeft = cur.minutesLeft;
        case 'paused':
          r
            ..status = 'paused'
            ..label = 'Paused'
            ..percent = cur.percent
            ..minutesLeft = cur.minutesLeft;
        case 'done':
          r
            ..status = 'done'
            ..label = 'Finished'
            ..percent = 100;
        default:
          r
            ..status = 'failed'
            ..label = 'Failed / cancelled'
            ..percent = cur.percent;
      }
      if (cur.layer != null && cur.layers != null) r.note = 'layer ${cur.layer} of ${cur.layers}';
    } else if (h != null) {
      r.on = h.printer;
      final where = 'layer ${h.layer}${h.layers.isNotEmpty ? ' of ${h.layers}' : ''}';
      if (h.state == 'FINISH') {
        r
          ..status = 'done'
          ..label = 'Finished'
          ..percent = 100;
      } else if (h.state == 'FAILED') {
        r
          ..status = 'failed'
          ..label = 'Failed / cancelled'
          ..note = 'stopped at $where';
      } else {
        r
          ..status = 'interrupted'
          ..label = 'Interrupted'
          ..note = 'last seen at $where, ${fmtTime(h.last)}';
      }
    }
    if (it.override.isNotEmpty && it.override != r.status) {
      const labels = {'waiting': 'Waiting', 'printing': 'Printing', 'done': 'Finished', 'failed': 'Failed / cancelled'};
      r
        ..status = it.override
        ..label = '${labels[it.override] ?? it.override} (set by you)';
      if (it.override == 'done') r.percent = 100;
      if (it.override == 'waiting') {
        r
          ..percent = null
          ..minutesLeft = null;
      }
    }
    res.items.add(r);
  }

  // learn each printer's speed against the estimates, and how long swaps really take
  final names = <String>[];
  for (final r in res.items) {
    if (!names.contains(r.printer)) names.add(r.printer);
  }
  for (final name in names) {
    final ratios = <double>[
      for (final r in res.items)
        if ((r.on ?? r.printer) == name && r.status == 'done' && r.took != null && r.hours > 0.5) r.took! / r.hours
    ];
    for (final r in res.items) {
      if (r.on == name && r.status == 'printing' && r.started != null && (r.percent ?? 0) >= 10 && r.hours > 0.5) {
        ratios.add(now.difference(r.started!).inSeconds / 3600 / (r.percent! / 100) / r.hours);
      }
    }
    final factor = ratios.isEmpty ? 1.0 : _median(ratios).clamp(0.8, 1.5).toDouble();
    final gaps = <double>[];
    final seq = hist.runs[name] ?? const [];
    for (var i = 0; i + 1 < seq.length; i++) {
      final a = seq[i], b = seq[i + 1];
      if (a.ended != null && b.start.isAfter(a.ended!)) {
        final g = b.start.difference(a.ended!).inSeconds / 60;
        if (g >= 2 && g <= 240) gaps.add(g); // ignore overnight gaps
      }
    }
    final swap = gaps.isEmpty ? plan.swapMinutes : _median(gaps).clamp(5.0, 90.0).toDouble();
    res.learned[name] = Learned(factor, swap, ratios.length, gaps.length);
  }

  // ETA: run each printer's list in order, starting now
  for (final name in names) {
    final lr = res.learned[name]!;
    final p = byName[name];
    var t = now;
    final ownRunning = res.items.any((r) => r.on == name && const {'printing', 'paused', 'stuck'}.contains(r.status));
    if (!ownRunning && p != null && (p.state == 'printing' || p.state == 'paused') && p.minutesLeft != null) {
      t = t.add(Duration(minutes: p.minutesLeft!)); // a job that isn't in the queue finishes first
    }
    for (final r in res.items) {
      if (r.printer != name || r.status == 'done' || r.status == 'failed') continue;
      if (const {'printing', 'paused', 'stuck'}.contains(r.status)) {
        var left = r.minutesLeft != null ? r.minutesLeft! / 60 : r.hours * lr.factor * (1 - (r.percent ?? 0) / 100);
        // blend the printer's own estimate with the pace seen so far
        if (r.started != null && r.percent != null && r.percent! >= 10 && r.percent! <= 97) {
          final el = now.difference(r.started!).inSeconds / 3600;
          final pace = el / (r.percent! / 100) - el;
          final w = 0.5 * (r.percent! / 50).clamp(0.0, 1.0).toDouble();
          left = (1 - w) * left + w * (pace < 0 ? 0 : pace);
        }
        r.eta = now.add(Duration(seconds: (left * 3600).round()));
        if (r.on == name) t = r.eta!;
      } else {
        t = t.add(Duration(seconds: ((lr.swapMinutes / 60 + r.hours * lr.factor) * 3600).round()));
        r.eta = t;
      }
    }
  }
  final etas = res.items.map((r) => r.eta).whereType<DateTime>().toList();
  if (etas.isNotEmpty) res.eta = etas.reduce((a, b) => a.isAfter(b) ? a : b);
  for (final k in ['done', 'printing', 'waiting', 'failed', 'stuck', 'paused', 'interrupted']) {
    res.count[k] = res.items.where((r) => r.status == k).length;
  }
  return res;
}
