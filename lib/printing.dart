// The Printing tab: what each printer is doing right now, plus recent finished/failed jobs.
import 'layers.dart';
import 'printer.dart';
import 'queue.dart';

class NowRow {
  NowRow(this.printer);
  final Printer printer;
  String status = 'idle'; // printing | done | failed | paused | stuck | offline_mid | idle | offline
  String label = '';
  String job = '';
  int? percent;
  String note = '';
  DateTime? started, eta;
}

class RecentRow {
  RecentRow(this.printer, this.job, this.ok, this.started, this.ended, this.where);
  final String printer, job, where;
  final bool ok;
  final DateTime started, ended;
}

List<NowRow> printingNow(List<Printer> printers, LayerLog layers, History hist, int stuckMinutes) {
  final now = DateTime.now();
  final out = <NowRow>[];
  for (final p in printers) {
    final r = NowRow(p)
      ..job = p.job
      ..percent = p.percent;
    final last = layers.last[p.serial];
    final run = hist.jobs[norm(p.job)];
    if (run != null && run.ended == null) r.started = run.start;
    final layerNote = p.layer != null && p.layers != null ? 'layer ${p.layer} of ${p.layers}' : '';
    switch (p.state) {
      case 'printing':
        final stuck = last != null && last.job == p.job && now.difference(last.at).inMinutes > stuckMinutes;
        r
          ..status = stuck ? 'stuck' : 'printing'
          ..label = stuck ? 'Stuck? No new layer for ${now.difference(last.at).inMinutes} min' : p.label
          ..note = layerNote;
        if (p.minutesLeft != null) r.eta = now.add(Duration(minutes: p.minutesLeft!));
      case 'paused':
        r
          ..status = 'paused'
          ..label = 'Paused'
          ..note = layerNote;
      case 'done':
        r
          ..status = 'done'
          ..label = 'Finished'
          ..note = 'waiting for the plate to be cleared';
      case 'failed':
        r
          ..status = 'failed'
          ..label = 'Failed / cancelled'
          ..note = layerNote;
      case 'offline':
        final mid = last != null && (last.state == 'RUNNING' || last.state == 'PAUSE');
        r
          ..status = mid ? 'offline_mid' : 'offline'
          ..label = mid ? 'Offline mid-print' : p.label
          ..job = mid ? last.job : ''
          ..percent = mid ? last.percent : null
          ..note = mid ? 'last seen at layer ${last.layer}${last.layers != null ? ' of ${last.layers}' : ''}' : p.problem;
      default:
        r
          ..status = 'idle'
          ..label = p.state == 'waiting' ? 'Waiting for data' : 'Idle';
    }
    out.add(r);
  }
  return out;
}

List<RecentRow> recentJobs(History hist, {int count = 12}) {
  final all = <RecentRow>[];
  hist.runs.forEach((printer, runs) {
    for (final j in runs) {
      if (j.ended == null) continue;
      all.add(RecentRow(printer, j.jobName, j.state == 'FINISH', j.start, j.ended!,
          'layer ${j.layer}${j.layers.isNotEmpty ? ' of ${j.layers}' : ''}'));
    }
  });
  all.sort((a, b) => b.ended.compareTo(a.ended));
  return all.take(count).toList();
}
