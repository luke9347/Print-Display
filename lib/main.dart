// Printer Display: Bambu Lab cameras, status, print queue and phone alerts.
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'app_state.dart';
import 'notify.dart';
import 'printer.dart';
import 'schedule.dart';
import 'share.dart';
import 'storage.dart';
import 'updater.dart';

const bg = Color(0xFF12161A), panel = Color(0xFF1B2127), line = Color(0xFF2D363F);
const textC = Color(0xFFEEF2F4), dim = Color(0xFF9AA7B1);
const cPrinting = Color(0xFF5CC8FF), cDone = Color(0xFF6FDC8C), cPaused = Color(0xFFFFC85C);
const cFailed = Color(0xFFFF7A70), cOffline = Color(0xFF66727C);

Color stateColor(String s) => switch (s) {
      'printing' => cPrinting,
      'done' => cDone,
      'paused' => cPaused,
      'failed' => cFailed,
      'idle' || 'waiting' => dim,
      _ => cOffline,
    };

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final updated = await finishUpdate(args);
  final state = AppState()..justUpdated = updated;
  state.start();
  runApp(PrinterDisplayApp(state));
}

class PrinterDisplayApp extends StatelessWidget {
  const PrinterDisplayApp(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Printer Display',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: bg,
          colorScheme: const ColorScheme.dark(primary: cPrinting, surface: panel),
          cardColor: panel,
          useMaterial3: true,
        ),
        home: Home(state),
      );
}

class Home extends StatefulWidget {
  const Home(this.state, {super.key});
  final AppState state;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int tab = 0;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.state,
        builder: (context, _) {
          final s = widget.state;
          final schedBad = (s.queue.count['failed'] ?? 0) + (s.queue.count['stuck'] ?? 0) +
              (s.queue.count['paused'] ?? 0) + (s.queue.count['interrupted'] ?? 0);
          final nowBad = s.now.where((r) => const {'failed', 'paused', 'stuck', 'offline_mid'}.contains(r.status)).length;
          final pages = [
            CamerasPage(s, onScreen: tab == 0),
            StatusPage(s),
            PrintingPage(s),
            SchedulePage(s),
            PrintersPage(s),
            SettingsPage(s),
          ];
          return Scaffold(
            body: SafeArea(
              child: Column(children: [
                if (s.update != null) _UpdateBanner(s),
                Expanded(child: IndexedStack(index: tab, children: pages)),
              ]),
            ),
            bottomNavigationBar: NavigationBar(
              selectedIndex: tab,
              onDestinationSelected: (i) => setState(() => tab = i),
              backgroundColor: panel,
              destinations: [
                const NavigationDestination(icon: Icon(Icons.videocam_outlined), label: 'Cameras'),
                const NavigationDestination(icon: Icon(Icons.dashboard_outlined), label: 'Status'),
                NavigationDestination(
                    icon: Badge(isLabelVisible: nowBad > 0, label: Text('$nowBad'), child: const Icon(Icons.print)),
                    label: 'Printing'),
                NavigationDestination(
                    icon: Badge(
                        isLabelVisible: schedBad > 0, label: Text('$schedBad'), child: const Icon(Icons.event_note)),
                    label: 'Project Schedule'),
                NavigationDestination(
                    icon: Badge(
                        isLabelVisible: s.notAdded.isNotEmpty,
                        label: Text('${s.notAdded.length}'),
                        child: const Icon(Icons.print_outlined)),
                    label: 'Printers'),
                const NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'Settings'),
              ],
            ),
          );
        },
      );
}

class _UpdateBanner extends StatelessWidget {
  const _UpdateBanner(this.s);
  final AppState s;

  @override
  Widget build(BuildContext context) => Container(
        color: const Color(0xFF173247),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          const Icon(Icons.system_update_alt, color: cPrinting),
          const SizedBox(width: 12),
          Expanded(
            child: s.updateProgress == null
                ? Text('A new version is available (build ${s.update!.build}). '
                    'Updating restarts the app in a few seconds.')
                : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(s.updateStatus),
                    const SizedBox(height: 4),
                    LinearProgressIndicator(value: s.updateProgress, color: cPrinting, backgroundColor: line),
                  ]),
          ),
          const SizedBox(width: 12),
          if (s.updateProgress == null)
            FilledButton(onPressed: s.installUpdate, child: const Text('Update now')),
        ]),
      );
}

// ------------------------------------------------------------------ cameras

class CamerasPage extends StatefulWidget {
  const CamerasPage(this.s, {super.key, this.onScreen = true});
  final AppState s;
  final bool onScreen;
  @override
  State<CamerasPage> createState() => _CamerasPageState();
}

class _CamerasPageState extends State<CamerasPage> {
  String? selected; // null = all cameras, otherwise a printer's serial

  void _toggleSplit(AppState s) {
    s.settings.cameraSplit = !s.settings.cameraSplit;
    s.saveSettings();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    if (s.printers.isEmpty) return const _Empty('No printers yet. Add them in the Printers tab.');
    final sel = s.printers.where((p) => p.serial == selected).firstOrNull;
    final visible = !widget.onScreen ? <String>{} : (sel == null ? {for (final p in s.printers) p.serial} : {sel.serial});
    WidgetsBinding.instance.addPostFrameCallback((_) => s.setVisibleCameras(visible));
    return Column(children: [
      // printer list: All + one tab per printer
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
        child: Row(children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Wrap(spacing: 8, children: [
                ChoiceChip(
                    label: const Text('All'),
                    selected: sel == null,
                    onSelected: (_) => setState(() => selected = null)),
                for (final p in s.printers)
                  ChoiceChip(
                    avatar: CircleAvatar(backgroundColor: stateColor(p.state), radius: 5),
                    label: Text(p.name),
                    selected: sel == p,
                    onSelected: (_) => setState(() => selected = p.serial),
                  ),
              ]),
            ),
          ),
          if (sel == null)
            IconButton(
              tooltip: s.settings.camerasFit ? 'Fit to window (click to scroll instead)' : 'Scrolling (click to fit all)',
              icon: Icon(s.settings.camerasFit ? Icons.fit_screen : Icons.view_agenda_outlined),
              onPressed: () {
                s.settings.camerasFit = !s.settings.camerasFit;
                s.saveSettings();
              },
            )
          else
            FilledButton.tonalIcon(
              onPressed: () => _toggleSplit(s),
              icon: Icon(s.settings.cameraSplit ? Icons.fullscreen : Icons.vertical_split_outlined),
              label: Text(s.settings.cameraSplit ? 'Camera only' : 'Show status'),
            ),
        ]),
      ),
      Expanded(child: sel == null ? _all(s) : _single(s, sel)),
    ]);
  }

  Widget _all(AppState s) => LayoutBuilder(builder: (context, box) {
        const gap = 10.0, aspect = 16 / 10;
        final n = s.printers.length;
        if (!s.settings.camerasFit) {
          final cols = box.maxWidth > 900 ? 2 : 1;
          return GridView.count(
            padding: const EdgeInsets.all(gap),
            crossAxisCount: cols,
            mainAxisSpacing: gap,
            crossAxisSpacing: gap,
            childAspectRatio: aspect,
            children: [for (final p in s.printers) _CameraTile(s, p, onOpen: () => setState(() => selected = p.serial))],
          );
        }
        // fit every camera in the window: pick the column count that gives the biggest tiles
        var best = (cols: 1, w: 0.0, h: 0.0);
        for (var cols = 1; cols <= n; cols++) {
          final rows = (n / cols).ceil();
          var w = (box.maxWidth - (cols + 1) * gap) / cols;
          var h = w / aspect;
          if (rows * h + (rows + 1) * gap > box.maxHeight) {
            h = (box.maxHeight - (rows + 1) * gap) / rows;
            w = h * aspect;
          }
          if (w * h > best.w * best.h) best = (cols: cols, w: w, h: h);
        }
        final rows = (n / best.cols).ceil();
        return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (var r = 0; r < rows; r++)
              Padding(
                padding: const EdgeInsets.all(gap / 2),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final p in s.printers.skip(r * best.cols).take(best.cols))
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: gap / 2),
                      child: SizedBox(
                          width: best.w,
                          height: best.h,
                          child: _CameraTile(s, p, onOpen: () => setState(() => selected = p.serial))),
                    ),
                ]),
              ),
          ]),
        );
      });

  Widget _single(AppState s, Printer p) => Padding(
        padding: const EdgeInsets.all(10),
        child: LayoutBuilder(builder: (context, box) {
          final split = s.settings.cameraSplit;
          final cam = _CameraTile(s, p);
          if (!split) return cam;
          final wide = box.maxWidth > box.maxHeight;
          final status = _StatusCard(s, p);
          return wide
              ? Row(children: [
                  Expanded(flex: 3, child: cam),
                  const SizedBox(width: 10),
                  Expanded(flex: 2, child: status),
                ])
              : Column(children: [
                  Expanded(flex: 3, child: cam),
                  const SizedBox(height: 10),
                  Expanded(flex: 2, child: status),
                ]);
        }),
      );
}

class _CameraTile extends StatelessWidget {
  const _CameraTile(this.s, this.p, {this.onOpen});
  final AppState s;
  final Printer p;
  final VoidCallback? onOpen; // tap a tile in "All" to open that printer's camera

  @override
  Widget build(BuildContext context) {
    final cam = s.cameras[p.serial];
    final live = p.state == 'printing' || p.state == 'paused';
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        color: Colors.black,
        child: Stack(fit: StackFit.expand, children: [
          if (cam != null) cam.view(),
          if (onOpen != null) Positioned.fill(child: GestureDetector(onDoubleTap: onOpen, behavior: HitTestBehavior.translucent)),
          Positioned(
            top: 8,
            right: 8,
            child: IconButton.filledTonal(
              tooltip: 'Refresh camera',
              onPressed: () => cam?.refresh(),
              icon: const Icon(Icons.refresh),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              color: Colors.black.withValues(alpha: 0.72),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(children: [
                Expanded(child: Text(p.name, style: const TextStyle(fontSize: 17), overflow: TextOverflow.ellipsis)),
                Text(live && p.percent != null ? '${p.label} ${p.percent}%' : p.label,
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: stateColor(p.state))),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------------ status

class StatusPage extends StatelessWidget {
  const StatusPage(this.s, {super.key});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    if (s.printers.isEmpty) return const _Empty('No printers yet. Add them in the Printers tab.');
    return LayoutBuilder(builder: (context, box) {
      final cols = box.maxWidth > 1100 ? 4 : (box.maxWidth > 560 ? 2 : 1);
      return GridView.count(
        padding: const EdgeInsets.all(10),
        crossAxisCount: cols,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: cols == 1 ? 1.6 : 0.95,
        children: [for (final p in s.printers) _StatusCard(s, p)],
      );
    });
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard(this.s, this.p);
  final AppState s;
  final Printer p;

  @override
  Widget build(BuildContext context) {
    final c = stateColor(p.state);
    final meta = <String>[];
    if (p.minutesLeft != null) {
      final m = p.minutesLeft!;
      meta.add('${m >= 60 ? '${m ~/ 60} h ${m % 60} min' : '$m min'} left');
      if (p.state == 'printing' && m > 0) meta.add('done ${fmtTime(DateTime.now().add(Duration(minutes: m)))}');
    }
    if (p.layers != null) meta.add('layer ${p.layer ?? 0} of ${p.layers}');
    final note = [
      if (p.problem.isNotEmpty && !p.connected) p.problem,
      if (meta.isNotEmpty) meta.join(', '),
      s.layers.resumeNote(p.serial, p.state),
    ].where((x) => x.isNotEmpty).join(' · ');
    return Container(
      decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(8)),
      padding: const EdgeInsets.all(18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(p.name, style: const TextStyle(fontSize: 22, color: dim)),
        const SizedBox(height: 4),
        Text(p.label, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: c)),
        if (p.percent != null)
          FittedBox(
              child: Text('${p.percent}%',
                  style: const TextStyle(fontSize: 96, fontWeight: FontWeight.w700, height: 1.05))),
        if (p.percent != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: LinearProgressIndicator(
                value: (p.percent ?? 0) / 100, minHeight: 10, color: c, backgroundColor: line),
          ),
        const Spacer(),
        if (p.job.isNotEmpty) Text(p.job, style: const TextStyle(fontSize: 18), overflow: TextOverflow.ellipsis),
        if (note.isNotEmpty) Text(note, style: const TextStyle(fontSize: 15, color: dim), maxLines: 3),
        const SizedBox(height: 6),
        Wrap(spacing: 18, children: [
          for (final (l, t) in p.temps)
            Text.rich(TextSpan(text: '$l ', style: const TextStyle(color: dim, fontSize: 15), children: [
              TextSpan(text: '$t°C', style: const TextStyle(color: textC, fontWeight: FontWeight.w600))
            ])),
        ]),
      ]),
    );
  }
}

// ------------------------------------------------------------------ status rows (shared look)

Color statusColor(String st) => switch (st) {
      'done' => cDone,
      'printing' => cPaused,
      'waiting' || 'idle' || 'offline' => line,
      _ => cFailed,
    };

class StatusRow extends StatelessWidget {
  const StatusRow({
    super.key,
    required this.status,
    required this.title,
    required this.subtitle,
    required this.middle,
    required this.label,
    this.percent,
    this.notes = const [],
    this.when = '',
    this.trailing,
  });
  final String status, title, subtitle, middle, label, when;
  final int? percent;
  final List<String> notes;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = statusColor(status);
    final quiet = const {'waiting', 'idle', 'offline'}.contains(status);
    final icon = switch (status) {
      'done' => Icons.check,
      'waiting' || 'printing' || 'idle' || 'offline' => null,
      _ => Icons.close,
    };
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: panel,
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: c, width: 5)),
      ),
      child: Row(children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: quiet ? null : c,
            border: quiet ? Border.all(color: line, width: 2) : null,
          ),
          child: icon == null ? null : Icon(icon, size: 18, color: bg),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 5,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
            Text(subtitle, style: const TextStyle(color: dim, fontSize: 14), overflow: TextOverflow.ellipsis),
          ]),
        ),
        Expanded(
            flex: 6,
            child: Text(middle, style: const TextStyle(color: dim, fontSize: 14), overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 12),
        Expanded(
          flex: 5,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(status == 'printing' && percent != null ? '$label $percent%' : label,
                style: TextStyle(fontWeight: FontWeight.w600, color: quiet ? dim : c)),
            if (percent != null && const {'printing', 'paused', 'stuck'}.contains(status))
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                      value: (percent ?? 0) / 100, minHeight: 8, color: c, backgroundColor: line),
                ),
              ),
            if (notes.where((n) => n.isNotEmpty).isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(notes.where((n) => n.isNotEmpty).join(' · '),
                      style: const TextStyle(color: dim, fontSize: 13))),
          ]),
        ),
        SizedBox(width: 118, child: Text(when, textAlign: TextAlign.right)),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

Widget sectionTitle(String t, [String right = '']) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 4),
      child: Row(children: [
        Expanded(child: Text(t, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: dim))),
        Text(right, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: dim)),
      ]),
    );

// ------------------------------------------------------------------ printing (what's on each printer now)

class PrintingPage extends StatelessWidget {
  const PrintingPage(this.s, {super.key});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    if (s.printers.isEmpty) return const _Empty('No printers yet. Add them in the Printers tab.');
    final busy = s.now.where((r) => r.status == 'printing').length;
    final ends = s.now.map((r) => r.eta).whereType<DateTime>().toList();
    final last = ends.isEmpty ? null : ends.reduce((a, b) => a.isAfter(b) ? a : b);
    final bad = s.now.where((r) => const {'failed', 'paused', 'stuck', 'offline_mid'}.contains(r.status)).length;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 14, 16, 24), children: [
      Wrap(crossAxisAlignment: WrapCrossAlignment.end, spacing: 18, runSpacing: 4, children: [
        Text(busy == 0 ? 'Nothing printing' : '$busy printing',
            style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
        if (last != null) Text('last one done ≈ ${fmtTime(last)}', style: const TextStyle(color: dim, fontSize: 16)),
        if (bad > 0) Text('$bad need attention', style: const TextStyle(color: cFailed, fontSize: 16)),
      ]),
      sectionTitle('NOW'),
      for (final r in s.now)
        StatusRow(
          status: r.status == 'offline_mid' ? 'interrupted' : r.status,
          title: r.printer.name,
          subtitle: r.printer.modelName,
          middle: r.job.isEmpty ? '' : r.job,
          label: r.label,
          percent: r.percent,
          notes: [r.note, if (r.started != null) 'started ${fmtTime(r.started)}'],
          when: fmtTime(r.eta),
        ),
      if (s.recent.isNotEmpty) sectionTitle('RECENT'),
      for (final j in s.recent)
        StatusRow(
          status: j.ok ? 'done' : 'failed',
          title: j.job,
          subtitle: j.printer,
          middle: '',
          label: j.ok ? 'Finished' : 'Failed / cancelled',
          notes: [
            if (!j.ok) 'stopped at ${j.where}',
            'took ${fmtDuration(j.ended.difference(j.started).inSeconds / 3600)}',
          ],
          when: fmtTime(j.ended),
        ),
    ]);
  }
}

// ------------------------------------------------------------------ project schedule (editable)

class SchedulePage extends StatelessWidget {
  const SchedulePage(this.s, {super.key});
  final AppState s;

  Future<void> _edit(BuildContext context, PlanItem? item, {int? insertAt}) async {
    final r = await showDialog<PlanItem>(
        context: context, builder: (_) => PlanDialog(item, [for (final p in s.printers) p.name]));
    if (r == null) return;
    if (item == null) {
      s.schedule.items.insert(insertAt ?? s.schedule.items.length, r);
    } else {
      item
        ..printer = r.printer
        ..file = r.file
        ..plate = r.plate
        ..contents = r.contents
        ..hours = r.hours
        ..override = r.override;
    }
    s.saveSchedule();
  }

  void _move(int i, int by) {
    final items = s.schedule.items;
    final it = items[i];
    // move within the same printer's list: swap with the next/previous row of that printer
    var j = i + by;
    while (j >= 0 && j < items.length && items[j].printer != it.printer) {
      j += by;
    }
    if (j < 0 || j >= items.length) return;
    items[i] = items[j];
    items[j] = it;
    s.saveSchedule();
  }

  @override
  Widget build(BuildContext context) {
    final q = s.queue;
    final c = q.count;
    final bad = (c['failed'] ?? 0) + (c['stuck'] ?? 0) + (c['paused'] ?? 0) + (c['interrupted'] ?? 0);
    final rows = <Widget>[
      Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 18, runSpacing: 8, children: [
        Text(q.eta != null ? 'All done ≈ ${fmtTime(q.eta)}' : (q.items.isEmpty ? 'No plates scheduled' : 'Schedule complete'),
            style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
        Text('${c['done'] ?? 0} done · ${c['printing'] ?? 0} printing · ${c['waiting'] ?? 0} waiting'
            '${bad > 0 ? ' · $bad need attention' : ''}',
            style: const TextStyle(color: dim, fontSize: 16)),
        FilledButton.icon(onPressed: () => _edit(context, null), icon: const Icon(Icons.add), label: const Text('Add plate')),
        OutlinedButton.icon(
          icon: const Icon(Icons.file_download_outlined),
          label: const Text('Import from Excel'),
          onPressed: () async {
            final yes = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Replace the schedule?'),
                content: Text('This replaces every plate here with the ones in\n${s.queueFile.file.path}'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Replace')),
                ],
              ),
            );
            if (yes != true) return;
            final err = s.reimportSchedule();
            if (context.mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text(err ?? 'Imported ${s.schedule.items.length} plates.')));
            }
          },
        ),
      ]),
      if (s.shareStatus.isNotEmpty)
        Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(s.shareStatus,
                style: TextStyle(color: s.isFollower && !(s.shareClient?.connected ?? false) ? cFailed : dim, fontSize: 13))),
      if (q.error.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 6), child: Text(q.error, style: const TextStyle(color: cFailed))),
      const Padding(
        padding: EdgeInsets.only(top: 6),
        child: Text('Statuses follow the printers by job name ("file_plate_N"). '
            'Use ⋮ on a row to edit it, reorder it, or set its status yourself if it didn’t update.',
            style: TextStyle(color: dim, fontSize: 13)),
      ),
    ];
    String? last;
    for (final r in q.items) {
      if (r.printer != last) {
        last = r.printer;
        final mine = q.items.where((x) => x.printer == r.printer && x.eta != null).map((x) => x.eta!).toList();
        final end = mine.isEmpty ? null : mine.reduce((a, b) => a.isAfter(b) ? a : b);
        final lr = q.learned[r.printer];
        final bits = <String>[];
        if (lr != null && lr.samples > 0) {
          bits.add((lr.factor - 1).abs() < 0.03
              ? 'on estimate'
              : '${((lr.factor - 1).abs() * 100).round()}% ${lr.factor > 1 ? 'slower' : 'faster'} than estimates');
        }
        if (lr != null && lr.swapsSeen > 0) bits.add('swaps ~${lr.swapMinutes.round()} min');
        rows.add(sectionTitle('${r.printer}${bits.isEmpty ? '' : '  · ${bits.join(' · ')}'}',
            end != null ? 'done ≈ ${fmtTime(end)}' : 'all done'));
      }
      final item = s.schedule.items[r.index];
      rows.add(StatusRow(
        status: r.status,
        title: r.file,
        subtitle: 'plate ${r.plate} · est. ${fmtDuration(r.hours)}${r.on != null && r.on != r.printer ? ' · on ${r.on}' : ''}'
            '${(() { final f = matchFile(s.scheduleFiles, r.file); return f == null ? ' · no .3mf found' : ' · ${f.name}'; })()}',
        middle: r.contents,
        label: r.label,
        percent: r.percent,
        notes: [
          r.note,
          if (r.status == 'done' && r.took != null)
            'took ${fmtDuration(r.took!)}'
          else if (r.started != null && r.status != 'waiting')
            'started ${fmtTime(r.started)}',
        ],
        when: r.status == 'done' ? fmtTime(r.finished) : fmtTime(r.eta),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          Builder(builder: (context) {
            final f = matchFile(s.scheduleFiles, r.file);
            return IconButton(
              tooltip: f == null
                  ? 'No .3mf named "${r.file}" found${s.isFollower ? ' on the boss' : ' in the folders set in Settings'}'
                  : '${s.isFollower ? 'Download and open' : 'Open'} ${f.name} (plate ${r.plate})',
              icon: Icon(s.isFollower ? Icons.download_outlined : Icons.file_open_outlined,
                  color: f == null ? dim.withValues(alpha: 0.4) : null),
              onPressed: f == null
                  ? null
                  : () async {
                      final msg = await s.openScheduleFile(f);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$msg · print plate ${r.plate}')));
                      }
                    },
            );
          }),
          PopupMenuButton<String>(
          tooltip: 'Edit',
          onSelected: (v) async {
            switch (v) {
              case 'edit':
                await _edit(context, item);
              case 'add':
                await _edit(context, null, insertAt: r.index + 1);
              case 'up':
                _move(r.index, -1);
              case 'down':
                _move(r.index, 1);
              case 'delete':
                s.schedule.items.removeAt(r.index);
                s.saveSchedule();
              default: // status overrides
                item.override = v == 'auto' ? '' : v;
                s.saveSchedule();
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'edit', child: Text('Edit…')),
            const PopupMenuItem(value: 'add', child: Text('Add a plate after this…')),
            const PopupMenuItem(value: 'up', child: Text('Move up')),
            const PopupMenuItem(value: 'down', child: Text('Move down')),
            const PopupMenuDivider(),
            CheckedPopupMenuItem(value: 'auto', checked: item.override.isEmpty, child: const Text('Status: follow the printer')),
            CheckedPopupMenuItem(value: 'waiting', checked: item.override == 'waiting', child: const Text('Mark waiting')),
            CheckedPopupMenuItem(value: 'printing', checked: item.override == 'printing', child: const Text('Mark printing')),
            CheckedPopupMenuItem(value: 'done', checked: item.override == 'done', child: const Text('Mark done')),
            CheckedPopupMenuItem(value: 'failed', checked: item.override == 'failed', child: const Text('Mark failed')),
            const PopupMenuDivider(),
            const PopupMenuItem(value: 'delete', child: Text('Delete', style: TextStyle(color: cFailed))),
          ],
        ),
        ]),
      ));
    }
    return ListView(padding: const EdgeInsets.fromLTRB(16, 14, 16, 24), children: rows);
  }
}

class PlanDialog extends StatefulWidget {
  const PlanDialog(this.item, this.printers, {super.key});
  final PlanItem? item;
  final List<String> printers;
  @override
  State<PlanDialog> createState() => _PlanDialogState();
}

class _PlanDialogState extends State<PlanDialog> {
  late String printer = widget.item?.printer ?? (widget.printers.isNotEmpty ? widget.printers.first : '');
  late final file = TextEditingController(text: widget.item?.file ?? '');
  late final plate = TextEditingController(text: '${widget.item?.plate ?? 1}');
  late final contents = TextEditingController(text: widget.item?.contents ?? '');
  late final time = TextEditingController(
      text: widget.item == null
          ? ''
          : '${(widget.item!.hours * 60).round() ~/ 60}:${((widget.item!.hours * 60).round() % 60).toString().padLeft(2, '0')}');
  late String chosenStatus = widget.item?.override ?? '';
  String error = '';

  double? _hours(String t) {
    final m = RegExp(r'^\s*(\d+)\s*[:h]\s*(\d{1,2})\s*m?\s*$').firstMatch(t);
    if (m != null) return int.parse(m.group(1)!) + int.parse(m.group(2)!) / 60;
    return double.tryParse(t.trim());
  }

  @override
  Widget build(BuildContext context) {
    final names = {...widget.printers, if (printer.isNotEmpty) printer}.toList();
    return AlertDialog(
      title: Text(widget.item == null ? 'Add a plate' : 'Edit plate'),
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<String>(
            initialValue: printer.isEmpty ? null : printer,
            decoration: const InputDecoration(labelText: 'Printer'),
            items: [for (final n in names) DropdownMenuItem(value: n, child: Text(n))],
            onChanged: (v) => setState(() => printer = v ?? printer),
          ),
          TextField(controller: file, decoration: const InputDecoration(labelText: 'File (as named in Bambu Studio)')),
          TextField(controller: plate, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Plate')),
          TextField(controller: contents, decoration: const InputDecoration(labelText: 'What’s on it')),
          TextField(controller: time, decoration: const InputDecoration(labelText: 'Print time (h:mm)', hintText: '5:04')),
          DropdownButtonFormField<String>(
            initialValue: chosenStatus,
            decoration: const InputDecoration(labelText: 'Status'),
            items: const [
              DropdownMenuItem(value: '', child: Text('Follow the printer')),
              DropdownMenuItem(value: 'waiting', child: Text('Waiting (set by you)')),
              DropdownMenuItem(value: 'printing', child: Text('Printing (set by you)')),
              DropdownMenuItem(value: 'done', child: Text('Done (set by you)')),
              DropdownMenuItem(value: 'failed', child: Text('Failed (set by you)')),
            ],
            onChanged: (v) => setState(() => chosenStatus = v ?? ''),
          ),
          if (error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error, style: const TextStyle(color: cFailed))),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final h = _hours(time.text);
            final pl = int.tryParse(plate.text.trim());
            if (printer.isEmpty || file.text.trim().isEmpty || pl == null || h == null) {
              setState(() => error = 'Fill in the printer, file, plate number and a print time like 5:04.');
              return;
            }
            Navigator.pop(context, PlanItem(printer, file.text.trim(), pl, contents.text.trim(), h, chosenStatus));
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ printers (setup)

const serialModels = {
  '01S': 'C11', '01P': 'C12', '030': 'N1', '039': 'N2S', '00M': 'BL-P001',
  '00W': 'BL-P002', '03W': 'C13', '094': 'O1D', '31B': 'O1C2', '20P': 'N6',
};

class PrintersPage extends StatelessWidget {
  const PrintersPage(this.s, {super.key});
  final AppState s;

  Future<String?> _ask(BuildContext context, String title, {String text = '', String hint = ''}) {
    final c = TextEditingController(text: text);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, decoration: InputDecoration(hintText: hint)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('OK')),
        ],
      ),
    );
  }

  void _say(BuildContext context, String result) {
    final msg = switch (result) {
      'ok' => 'Connected.',
      'wrong' => 'The printer rejected that code. Check it and try again.',
      _ => "Couldn't reach the printer. Check that it's on, then try again.",
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _manualAdd(BuildContext context) async {
    final serial = TextEditingController(), ip = TextEditingController();
    final code = TextEditingController(), name = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add a printer by IP address'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Name (optional)')),
          TextField(controller: ip, decoration: const InputDecoration(labelText: 'IP address')),
          TextField(controller: serial, decoration: const InputDecoration(labelText: 'Serial number')),
          TextField(controller: code, decoration: const InputDecoration(labelText: 'Access code')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final sn = serial.text.trim().toUpperCase();
    final model = sn.length >= 3 ? (serialModels[sn.substring(0, 3)] ?? '') : '';
    final r = await s.addPrinter(sn, ip.text.trim(), model, name.text, code.text.trim());
    if (context.mounted) _say(context, r);
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('YOUR PRINTERS', style: TextStyle(color: dim, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
      for (final p in s.printers)
        Card(
          child: ListTile(
            title: Text(p.name, style: const TextStyle(fontSize: 18)),
            subtitle: Text('${p.modelName} · ${p.ip} · serial ending '
                '${p.serial.substring(p.serial.length - 4)}\n${p.connected ? 'Connected' : p.label}'),
            isThreeLine: true,
            trailing: Wrap(spacing: 4, children: [
              TextButton(
                  onPressed: () async {
                    final v = await _ask(context, 'New access code for ${p.name}', hint: 'From the printer screen');
                    if (v != null && v.isNotEmpty && context.mounted) _say(context, await s.changeCode(p, v));
                  },
                  child: const Text('Change code')),
              TextButton(
                  onPressed: () async {
                    final v = await _ask(context, 'Rename ${p.name}', text: p.name);
                    if (v != null) s.rename(p, v);
                  },
                  child: const Text('Rename')),
              TextButton(
                  onPressed: () async {
                    final yes = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text('Remove ${p.name}?'),
                        content: const Text('You can add it again later with its access code.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
                        ],
                      ),
                    );
                    if (yes == true) s.remove(p);
                  },
                  child: const Text('Remove', style: TextStyle(color: cFailed))),
            ]),
          ),
        ),
      const SizedBox(height: 20),
      const Text('FOUND ON YOUR NETWORK',
          style: TextStyle(color: dim, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
      if (s.notAdded.isEmpty)
        const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Text('No other printers found. They show up here within a few seconds of being turned on.',
                style: TextStyle(color: dim))),
      for (final f in s.notAdded)
        Card(
          child: ListTile(
            title: Text(f.name),
            subtitle: Text('${modelNames[f.model] ?? f.model} · ${f.ip} · serial ending '
                '${f.serial.substring(f.serial.length - 4)}'),
            trailing: FilledButton(
              onPressed: () async {
                final v = await _ask(context, 'Access code for ${f.name}',
                    hint: "From the printer's network / LAN settings");
                if (v != null && v.isNotEmpty && context.mounted) {
                  _say(context, await s.addPrinter(f.serial, f.ip, f.model, f.name, v));
                }
              },
              child: const Text('Add'),
            ),
          ),
        ),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
            onPressed: () => _manualAdd(context), icon: const Icon(Icons.add), label: const Text('Add by IP address')),
      ),
    ]);
  }
}

// ------------------------------------------------------------------ settings

class SettingsPage extends StatefulWidget {
  const SettingsPage(this.s, {super.key});
  final AppState s;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final server = TextEditingController(text: widget.s.settings.ntfyServer);
  late final topic = TextEditingController(text: widget.s.settings.ntfyTopic);
  late final stuck = TextEditingController(text: '${widget.s.settings.stuckMinutes}');
  late final bossAddr = TextEditingController(text: widget.s.settings.bossAddress);
  late final shareKey = TextEditingController(text: widget.s.settings.shareKey);
  late final folders = TextEditingController(text: widget.s.settings.shareFolders);
  String testResult = '';
  List<String> myAddresses = [];

  @override
  void initState() {
    super.initState();
    localAddresses().then((a) {
      if (mounted) setState(() => myAddresses = a);
    });
  }

  Future<void> _applySharing() async {
    final st = widget.s.settings;
    st.bossAddress = bossAddr.text.trim();
    if (st.shareRole == 'follow') st.shareKey = shareKey.text.trim();
    st.shareFolders = folders.text.trim();
    widget.s.saveSettings();
    await widget.s.applySharing();
    if (mounted) setState(() => shareKey.text = st.shareKey);
  }

  List<Widget> _sharingSection() {
    final st = widget.s.settings;
    return [
      const SizedBox(height: 28),
      const Text('SHARE THE PROJECT SCHEDULE', style: TextStyle(color: dim, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      const Text('One computer is the boss: it keeps the schedule and the .3mf files. The other follows it over your '
          'home Wi-Fi, sees the same schedule, can edit it, and can download each plate\'s .3mf.',
          style: TextStyle(color: dim)),
      const SizedBox(height: 10),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'off', label: Text('Off')),
          ButtonSegment(value: 'boss', label: Text('This computer is the boss')),
          ButtonSegment(value: 'follow', label: Text('Follow a boss')),
        ],
        selected: {st.shareRole},
        onSelectionChanged: (v) async {
          setState(() => st.shareRole = v.first);
          await _applySharing();
        },
      ),
      const SizedBox(height: 10),
      if (st.shareRole == 'boss') ...[
        SelectableText('On the other computer choose "Follow a boss" and enter:\n'
            '   Address: ${myAddresses.isEmpty ? '(this PC\'s IP address)' : myAddresses.map((a) => '$a:${st.sharePort}').join('  or  ')}\n'
            '   Access key: ${st.shareKey}',
            style: const TextStyle(fontSize: 15)),
        const SizedBox(height: 4),
        const Text('If Windows asks whether to allow Printer Display on private networks, choose Allow.',
            style: TextStyle(color: dim, fontSize: 13)),
        TextField(
            controller: folders,
            decoration: const InputDecoration(
                labelText: 'Folders with your .3mf files (separate with ;)', helperText: 'Subfolders are searched too'),
            onSubmitted: (_) => _applySharing()),
        const SizedBox(height: 8),
        Row(children: [
          FilledButton(onPressed: _applySharing, child: const Text('Save and rescan')),
          const SizedBox(width: 12),
          Text('${widget.s.fileIndex.files.length} .3mf files found', style: const TextStyle(color: dim)),
        ]),
      ],
      if (st.shareRole == 'follow') ...[
        TextField(
            controller: bossAddr,
            decoration: const InputDecoration(labelText: "Boss address (shown in the boss's Settings), e.g. 192.168.1.50:8765"),
            onSubmitted: (_) => _applySharing()),
        TextField(controller: shareKey, decoration: const InputDecoration(labelText: 'Access key'), onSubmitted: (_) => _applySharing()),
        const SizedBox(height: 8),
        FilledButton(onPressed: _applySharing, child: const Text('Connect')),
      ],
      if (widget.s.shareStatus.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text(widget.s.shareStatus, style: const TextStyle(color: dim))),
    ];
  }

  void _apply() {
    final st = widget.s.settings;
    st.ntfyServer = server.text.trim().isEmpty ? 'https://ntfy.sh' : server.text.trim();
    st.ntfyTopic = topic.text.trim();
    st.stuckMinutes = int.tryParse(stuck.text.trim()) ?? 45;
    widget.s.saveSettings();
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.s.settings;
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('PHONE NOTIFICATIONS (ntfy)',
          style: TextStyle(color: dim, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      const Text('Install the free ntfy app on your phone and subscribe to the topic below. '
          'Turn this on in one app only, or every alert arrives twice.', style: TextStyle(color: dim)),
      SwitchListTile(
        title: const Text('Send notifications from this computer'),
        subtitle: const Text('Finished, failed, paused, stuck, offline mid-print, queue complete'),
        value: st.notifyEnabled,
        onChanged: (v) => setState(() {
          st.notifyEnabled = v;
          _apply();
        }),
      ),
      TextField(controller: topic, decoration: const InputDecoration(labelText: 'Topic'), onSubmitted: (_) => _apply()),
      TextField(controller: server, decoration: const InputDecoration(labelText: 'Server'), onSubmitted: (_) => _apply()),
      TextField(
          controller: stuck,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Call it stuck after this many minutes without a new layer'),
          onSubmitted: (_) => _apply()),
      const SizedBox(height: 12),
      Row(children: [
        FilledButton(onPressed: () => setState(_apply), child: const Text('Save')),
        const SizedBox(width: 10),
        OutlinedButton(
          onPressed: () async {
            _apply();
            final r = await sendNtfy(st, 'Printer Display', 'Test: notifications are set up.', tags: 'printer');
            setState(() => testResult = r ?? 'Sent. Check your phone.');
          },
          child: const Text('Send a test'),
        ),
        const SizedBox(width: 12),
        Flexible(child: Text(testResult, style: const TextStyle(color: dim))),
      ]),
      const SizedBox(height: 28),
      const Text('CAMERAS (X1, H2C, X2D)', style: TextStyle(color: dim, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      const Text('A bigger buffer rides out Wi-Fi hiccups; the picture runs that many seconds behind live. '
          'Changes reconnect the cameras.', style: TextStyle(color: dim)),
      const SizedBox(height: 8),
      Row(children: [
        const Text('Buffer'),
        const SizedBox(width: 12),
        SegmentedButton<double>(
          segments: const [
            ButtonSegment(value: 0.5, label: Text('0.5 s')),
            ButtonSegment(value: 1, label: Text('1 s')),
            ButtonSegment(value: 2, label: Text('2 s')),
            ButtonSegment(value: 3, label: Text('3 s')),
            ButtonSegment(value: 5, label: Text('5 s')),
          ],
          selected: {st.cameraBuffer},
          onSelectionChanged: (v) => setState(() {
            st.cameraBuffer = v.first;
            widget.s.saveSettings();
            widget.s.applyCameraSettings();
          }),
        ),
      ]),
      SwitchListTile(
        title: const Text('Even frame pacing'),
        subtitle: const Text('Shows frames at a steady rhythm in step with your screen'),
        value: st.cameraSmooth,
        onChanged: (v) => setState(() {
          st.cameraSmooth = v;
          widget.s.saveSettings();
          widget.s.applyCameraSettings();
        }),
      ),
      SwitchListTile(
        title: const Text("Use the printer's frame timing"),
        subtitle: const Text('Off: frames are timed as they arrive. On: timed by the printer. Try both and keep the smoother one.'),
        value: st.cameraPrinterClock,
        onChanged: (v) => setState(() {
          st.cameraPrinterClock = v;
          widget.s.saveSettings();
          widget.s.applyCameraSettings();
        }),
      ),
      ..._sharingSection(),
      const SizedBox(height: 28),
      const Text('UPDATES', style: TextStyle(color: dim, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      Text(widget.s.updateStatus.isEmpty ? 'Checks GitHub for a new version at start-up and every 6 hours.' : widget.s.updateStatus,
          style: const TextStyle(color: dim)),
      const SizedBox(height: 8),
      Row(children: [
        OutlinedButton(onPressed: () => widget.s.checkUpdate(manual: true), child: const Text('Check now')),
        const SizedBox(width: 10),
        if (widget.s.update != null)
          FilledButton(onPressed: widget.s.installUpdate, child: Text('Update to build ${widget.s.update!.build}')),
      ]),
      const SizedBox(height: 28),
      const Text('FILES', style: TextStyle(color: dim, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      SelectableText('App folder: ${Paths.dir.path}\n'
          'Project schedule: ${Paths.file('schedule.json').path}\n'
          'Imported from: ${widget.s.schedule.source.isEmpty ? '(nothing yet)' : widget.s.schedule.source}\n'
          'Layer record: ${Paths.file('last-layers.json').path}\n'
          'Layer history: ${Paths.file('layer-history.csv').path}',
          style: const TextStyle(color: dim, height: 1.6)),
      const SizedBox(height: 10),
      Text('Printer Display 3.1 (build $buildNumber)', style: const TextStyle(color: dim)),
    ]);
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;
  @override
  Widget build(BuildContext context) =>
      Center(child: Text(text, style: const TextStyle(color: dim, fontSize: 18), textAlign: TextAlign.center));
}
