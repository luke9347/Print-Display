// Last-layer record for power cuts and shutdowns, plus the per-layer history the queue uses.
import 'dart:convert';
import 'dart:io';

import 'storage.dart';

class LayerRecord {
  LayerRecord(this.serial, this.name, this.job, this.state, this.layer, this.layers, this.percent, this.at,
      [this.endedAt]);
  final String serial, name, job, state;
  final int? layer, layers, percent;
  final DateTime at;
  DateTime? endedAt;

  Map<String, dynamic> toJson() => {
        'name': name, 'job': job, 'state': state, 'layer': layer, 'layers': layers,
        'percent': percent, 'at': at.millisecondsSinceEpoch / 1000,
        if (endedAt != null) 'ended_at': endedAt!.millisecondsSinceEpoch / 1000,
      };

  static LayerRecord? fromJson(String serial, Map d) {
    try {
      DateTime t(dynamic s) => DateTime.fromMillisecondsSinceEpoch(((s as num) * 1000).round());
      return LayerRecord(serial, '${d['name']}', '${d['job'] ?? ''}', '${d['state']}', d['layer'] as int?,
          d['layers'] as int?, d['percent'] as int?, t(d['at']), d['ended_at'] == null ? null : t(d['ended_at']));
    } catch (_) {
      return null;
    }
  }
}

class LayerLog {
  final Map<String, LayerRecord> last = {};

  File get _lastFile => Paths.file('last-layers.json');
  File get historyFile => Paths.file('layer-history.csv');

  void load() {
    try {
      final d = jsonDecode(_lastFile.readAsStringSync()) as Map;
      d.forEach((k, v) {
        final r = LayerRecord.fromJson('$k', v as Map);
        if (r != null) last['$k'] = r;
      });
    } catch (_) {}
  }

  /// Call on every status update. Saves when the layer or state changes.
  void update(String serial, String name, String rawState, String job, int? layer, int? layers, int? percent) {
    final old = last[serial];
    if (rawState == 'FINISH' || rawState == 'FAILED') {
      if (old != null && old.state != 'FINISH' && old.state != 'FAILED') {
        _save(LayerRecord(serial, old.name, old.job, rawState, old.layer, old.layers, old.percent, old.at,
            DateTime.now()));
      }
      return;
    }
    if (!(rawState == 'RUNNING' || rawState == 'PAUSE' || rawState == 'PREPARE') || layer == null) return;
    if (old != null && old.job == job && old.layer == layer && old.state == rawState) return;
    _save(LayerRecord(serial, name, job, rawState, layer, layers, percent, DateTime.now()));
  }

  void _save(LayerRecord r) {
    last[r.serial] = r;
    try {
      Paths.dir.createSync(recursive: true);
      final tmp = Paths.file('last-layers.json.tmp');
      final raf = tmp.openSync(mode: FileMode.write);
      raf.writeStringSync(const JsonEncoder.withIndent('  ')
          .convert({for (final e in last.entries) e.key: e.value.toJson()}));
      raf.flushSync(); // straight to disk, so a power cut doesn't lose it
      raf.closeSync();
      tmp.renameSync(_lastFile.path);
      final isNew = !historyFile.existsSync();
      final h = historyFile.openSync(mode: FileMode.append);
      if (isNew) h.writeStringSync('time,printer,job,state,layer,layers,percent\n');
      final t = r.endedAt ?? r.at;
      String two(int v) => v.toString().padLeft(2, '0');
      final ts = '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
      h.writeStringSync('$ts,"${r.name}","${r.job.replaceAll('"', "'")}",${r.state},'
          '${r.layer ?? ''},${r.layers ?? ''},${r.percent ?? ''}\n');
      h.flushSync();
      h.closeSync();
    } catch (_) {}
  }

  /// What the status card says when a print stopped without finishing.
  String resumeNote(String serial, String state) {
    final r = last[serial];
    if (r == null || r.state == 'FINISH' || state == 'printing' || state == 'paused') return '';
    var where = 'layer ${r.layer}${r.layers != null ? ' of ${r.layers}' : ''}';
    if (r.percent != null) where += ' (${r.percent}%)';
    final job = r.job.isNotEmpty ? ' of “${r.job}”' : '';
    final head = r.state == 'FAILED' ? 'Stopped at' : 'Print interrupted? Last seen at';
    return '$head $where$job, ${fmtTime(r.endedAt ?? r.at)}';
  }
}
