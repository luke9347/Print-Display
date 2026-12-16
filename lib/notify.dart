// Phone notifications through ntfy (free app, no account): finish, fail, pause, stuck,
// offline mid-print, and the whole queue done.
import 'package:http/http.dart' as http;

import 'layers.dart';
import 'printer.dart';
import 'queue.dart';
import 'storage.dart';

Future<String?> sendNtfy(Settings s, String title, String message,
    {String tags = '', String priority = 'default'}) async {
  if (s.ntfyTopic.trim().isEmpty) return 'No ntfy topic set';
  try {
    final r = await http.post(
      Uri.parse('${s.ntfyServer.replaceAll(RegExp(r'/+$'), '')}/${s.ntfyTopic.trim()}'),
      headers: {
        // HTTP headers must be plain ASCII; the tags add the emoji
        'Title': String.fromCharCodes(title.runes.where((c) => c < 128)).trim(),
        'Tags': tags,
        'Priority': priority,
      },
      body: message,
    ).timeout(const Duration(seconds: 15));
    return r.statusCode < 300 ? null : 'ntfy answered ${r.statusCode}';
  } catch (e) {
    return '$e';
  }
}

class _Seen {
  _Seen(this.state, this.job, this.where);
  String state, job, where;
  bool told = false;
}

class Notifier {
  final Map<String, _Seen> _prev = {};
  final Set<String> _flagged = {};
  final Map<String, (DateTime, _Seen)> _offlineSince = {};
  bool? _queueWasOpen;
  bool _primed = false;

  /// Call every ~20 s.
  void check(Settings s, List<Printer> printers, LayerLog layers, QueueResult? q) {
    final on = s.notifyEnabled && s.ntfyTopic.trim().isNotEmpty;
    final now = DateTime.now();
    for (final p in printers) {
      final st = p.state, job = p.job;
      final where = p.layer != null && p.layers != null ? 'layer ${p.layer} of ${p.layers}' : '';
      final pct = p.percent != null ? ' (${p.percent}%)' : '';
      final old = _prev[p.name];
      if (old != null && on && _primed) {
        final wasPrinting = old.state == 'printing' || old.state == 'paused';
        if (st == 'done' && wasPrinting) {
          var msg = '${p.name} finished ${old.job.isNotEmpty ? old.job : job}.';
          final next = q?.items.where((r) => r.printer == p.name && r.status == 'waiting').firstOrNull;
          if (next != null) msg += ' Next: ${next.file} plate ${next.plate} (${next.contents})';
          sendNtfy(s, '${p.name} finished', msg, tags: 'white_check_mark');
        } else if (st == 'failed' && wasPrinting) {
          sendNtfy(s, '${p.name} failed', '$job failed or was cancelled at $where$pct.', tags: 'x', priority: 'high');
        } else if (st == 'paused' && old.state == 'printing') {
          sendNtfy(s, '${p.name} paused', '$job paused at $where$pct. It may need you (filament, error).',
              tags: 'pause_button', priority: 'high');
        }
      }
      // stuck: printing but no new layer for a long time
      final last = layers.last[p.serial];
      final key = '${p.name}|$job';
      if (on && st == 'printing' && last != null && last.job == job &&
          now.difference(last.at).inMinutes > s.stuckMinutes && !_flagged.contains(key)) {
        _flagged.add(key);
        sendNtfy(s, '${p.name} looks stuck',
            '$job: no new layer for ${now.difference(last.at).inMinutes} min (still at $where$pct).',
            tags: 'warning', priority: 'high');
      }
      if (st == 'printing' && last != null && now.difference(last.at).inMinutes < 2) _flagged.remove(key);
      // offline in the middle of a print (more than 3 min)
      if (old != null && (old.state == 'printing' || old.state == 'paused') && st == 'offline') {
        _offlineSince.putIfAbsent(p.name, () => (now, old));
      }
      final off = _offlineSince[p.name];
      if (off != null) {
        if (st != 'offline') {
          _offlineSince.remove(p.name);
        } else if (now.difference(off.$1).inMinutes >= 3 && !off.$2.told && on) {
          off.$2.told = true;
          sendNtfy(s, '${p.name} offline',
              'Lost contact with ${p.name} while printing ${off.$2.job} '
              '(${off.$2.where.isEmpty ? 'unknown layer' : off.$2.where}). Power cut or Wi-Fi?',
              tags: 'electric_plug', priority: 'high');
        }
      }
      _prev[p.name] = _Seen(st, job, where);
    }
    if (q != null && q.items.isNotEmpty) {
      final open = q.items.any((r) => r.status != 'done');
      if (on && _queueWasOpen == true && !open) {
        sendNtfy(s, 'Queue complete', 'All ${q.items.length} plates in the print queue are done.', tags: 'tada');
      }
      _queueWasOpen = open;
    }
    _primed = true; // the first pass only learns the current state, so a restart sends nothing old
  }
}
