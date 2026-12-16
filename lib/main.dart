// Printer Display: Bambu Lab cameras, status, print queue and phone alerts.
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'app_state.dart';
import 'notify.dart';
import 'printer.dart';
import 'queue.dart';
import 'storage.dart';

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

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final state = AppState();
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
          final bad = (s.queue.count['failed'] ?? 0) + (s.queue.count['stuck'] ?? 0) +
              (s.queue.count['paused'] ?? 0) + (s.queue.count['interrupted'] ?? 0);
          final pages = [
            CamerasPage(s),
            StatusPage(s),
            QueuePage(s),
            PrintersPage(s),
            SettingsPage(s),
          ];
          return Scaffold(
            body: SafeArea(child: IndexedStack(index: tab, children: pages)),
            bottomNavigationBar: NavigationBar(
              selectedIndex: tab,
              onDestinationSelected: (i) => setState(() => tab = i),
              backgroundColor: panel,
              destinations: [
                const NavigationDestination(icon: Icon(Icons.videocam_outlined), label: 'Cameras'),
                const NavigationDestination(icon: Icon(Icons.dashboard_outlined), label: 'Status'),
                NavigationDestination(
                    icon: Badge(isLabelVisible: bad > 0, label: Text('$bad'), child: const Icon(Icons.list_alt)),
                    label: 'Queue'),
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

// ------------------------------------------------------------------ cameras

class CamerasPage extends StatelessWidget {
  const CamerasPage(this.s, {super.key});
  final AppState s;

  @override
  Widget build(BuildContext context) {
    if (s.printers.isEmpty) return const _Empty('No printers yet. Add them in the Printers tab.');
    return LayoutBuilder(builder: (context, box) {
      final cols = box.maxWidth > 900 ? 2 : (box.maxWidth > box.maxHeight ? 2 : 1);
      return GridView.count(
        padding: const EdgeInsets.all(10),
        crossAxisCount: cols,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 16 / 10,
        children: [for (final p in s.printers) _CameraTile(s, p)],
      );
    });
  }
}

class _CameraTile extends StatelessWidget {
  const _CameraTile(this.s, this.p);
  final AppState s;
  final Printer p;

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

// ------------------------------------------------------------------ queue

class QueuePage extends StatelessWidget {
  const QueuePage(this.s, {super.key});
  final AppState s;

  Color _c(String st) => switch (st) {
        'done' => cDone,
        'printing' => cPaused,
        'waiting' => line,
        _ => cFailed,
      };

  @override
  Widget build(BuildContext context) {
    final q = s.queue;
    final c = q.count;
    final bad = (c['failed'] ?? 0) + (c['stuck'] ?? 0) + (c['paused'] ?? 0) + (c['interrupted'] ?? 0);
    final rows = <Widget>[
      Wrap(crossAxisAlignment: WrapCrossAlignment.end, spacing: 18, runSpacing: 4, children: [
        Text(
            q.eta != null
                ? 'All done ≈ ${fmtTime(q.eta)}'
                : (q.items.isEmpty ? 'Queue is empty' : 'Queue complete'),
            style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
        Text('${c['done'] ?? 0} done · ${c['printing'] ?? 0} printing · ${c['waiting'] ?? 0} waiting'
            '${bad > 0 ? ' · $bad need attention' : ''}',
            style: const TextStyle(color: dim, fontSize: 16)),
      ]),
      if (q.error.isNotEmpty) Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(q.error, style: const TextStyle(color: cFailed))),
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
        rows.add(Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 4),
          child: Row(children: [
            Text(r.printer, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: dim)),
            if (bits.isNotEmpty) Text('  · ${bits.join(' · ')}', style: const TextStyle(color: dim)),
            const Spacer(),
            Text(end != null ? 'done ≈ ${fmtTime(end)}' : 'all done',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: dim)),
          ]),
        ));
      }
      rows.add(_QueueRow(r, _c(r.status)));
    }
    return ListView(padding: const EdgeInsets.fromLTRB(16, 14, 16, 24), children: rows);
  }
}

class _QueueRow extends StatelessWidget {
  const _QueueRow(this.r, this.c);
  final QueueItem r;
  final Color c;

  @override
  Widget build(BuildContext context) {
    final notes = <String>[
      if (r.note.isNotEmpty) r.note,
      if (r.status == 'done' && r.took != null)
        'took ${fmtDuration(r.took!)} (est. ${fmtDuration(r.hours)})'
      else if (r.started != null && r.status != 'waiting')
        'started ${fmtTime(r.started)}',
    ];
    final icon = switch (r.status) {
      'done' => Icons.check,
      'waiting' => null,
      'printing' => null,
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
            color: r.status == 'waiting' ? null : c,
            border: r.status == 'waiting' ? Border.all(color: line, width: 2) : null,
          ),
          child: icon == null ? null : Icon(icon, size: 18, color: bg),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 5,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(r.file, style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
            Text('plate ${r.plate}${r.on != null && r.on != r.printer ? ' · on ${r.on}' : ''}',
                style: const TextStyle(color: dim, fontSize: 14)),
          ]),
        ),
        Expanded(
            flex: 6,
            child: Text(r.contents,
                style: const TextStyle(color: dim, fontSize: 14), overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 12),
        Expanded(
          flex: 5,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(r.status == 'printing' && r.percent != null ? '${r.label} ${r.percent}%' : r.label,
                style: TextStyle(fontWeight: FontWeight.w600, color: r.status == 'waiting' ? dim : c)),
            if (r.percent != null && const {'printing', 'paused', 'stuck'}.contains(r.status))
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                      value: (r.percent ?? 0) / 100, minHeight: 8, color: c, backgroundColor: line),
                ),
              ),
            if (notes.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(notes.join(' · '), style: const TextStyle(color: dim, fontSize: 13))),
          ]),
        ),
        SizedBox(
          width: 118,
          child: Text(r.status == 'done' ? fmtTime(r.finished) : fmtTime(r.eta), textAlign: TextAlign.right),
        ),
      ]),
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
  String testResult = '';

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
      const Text('FILES', style: TextStyle(color: dim, letterSpacing: 1.5, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      SelectableText('App folder: ${Paths.dir.path}\n'
          'Print queue: ${widget.s.queue.file}\n'
          'Layer record: ${Paths.file('last-layers.json').path}\n'
          'Layer history: ${Paths.file('layer-history.csv').path}',
          style: const TextStyle(color: dim, height: 1.6)),
      const SizedBox(height: 10),
      const Text('Printer Display 3.0', style: TextStyle(color: dim)),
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
