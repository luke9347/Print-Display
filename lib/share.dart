// Sharing the Project Schedule between two computers on the home network.
//
// The "boss" (e.g. PC Reborn) keeps the real schedule, the print history and the .3mf files and
// answers on a port (8765). A "follower" (e.g. the Surface) shows the boss's schedule, sends its
// edits back, and downloads .3mf files from it. Requests carry a short shared key.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'queue.dart' show norm;

String newShareKey() {
  const chars = 'abcdefghjkmnpqrstuvwxyz23456789';
  final r = Random.secure();
  return List.generate(8, (_) => chars[r.nextInt(chars.length)]).join();
}

/// This computer's addresses on the home network, for showing in Settings.
Future<List<String>> localAddresses() async {
  try {
    final list = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
    return [
      for (final n in list)
        for (final a in n.addresses)
          if (a.address.startsWith('192.168.') || a.address.startsWith('10.') || a.address.startsWith('172.')) a.address
    ];
  } catch (_) {
    return [];
  }
}

// ------------------------------------------------------------------ .3mf files

class FileEntry {
  FileEntry(this.name, this.size, [this.path = '']);
  final String name, path; // path only on the boss
  final int size;
  Map<String, dynamic> toJson() => {'name': name, 'size': size};
}

/// Finds .3mf files in the folders listed in Settings and matches them to schedule rows by name.
class FileIndex {
  List<FileEntry> files = [];
  DateTime _scanned = DateTime(2000);

  bool _busy = false;

  /// Rescans in the background (at most once a minute unless forced).
  void scan(String folders, {bool force = false}) {
    if (_busy || (!force && DateTime.now().difference(_scanned).inSeconds < 60)) return;
    _scanned = DateTime.now();
    _busy = true;
    final home = Platform.environment['USERPROFILE'] ?? '';
    Isolate.run(() => _scanFolders(folders, home)).then((r) => files = r).whenComplete(() => _busy = false);
  }

  static List<FileEntry> _scanFolders(String folders, String home) {
    final out = <String, FileEntry>{};
    for (var raw in folders.split(RegExp(r'[;\n]'))) {
      raw = raw.trim();
      if (raw.isEmpty) continue;
      final dir = Directory(raw.replaceAll('%USERPROFILE%', home));
      if (!dir.existsSync()) continue;
      _walk(dir, 0, out);
    }
    return out.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  static void _walk(Directory d, int depth, Map<String, FileEntry> out) {
    if (depth > 4) return;
    List<FileSystemEntity> list;
    try {
      list = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in list) {
      if (e is File && e.path.toLowerCase().endsWith('.3mf')) {
        final name = e.uri.pathSegments.last;
        try {
          final st = e.statSync();
          final prev = out[name.toLowerCase()];
          // same name in two folders: keep the newest
          if (prev == null || File(prev.path).statSync().modified.isBefore(st.modified)) {
            out[name.toLowerCase()] = FileEntry(name, st.size, e.path);
          }
        } catch (_) {}
      } else if (e is Directory) {
        final n = e.uri.pathSegments.where((x) => x.isNotEmpty).last;
        if (!n.startsWith('.') && !n.startsWith('_to_delete')) _walk(e, depth + 1, out);
      }
    }
  }
}

/// The .3mf for a schedule row: same name (ignoring spaces/underscores/case), else the closest
/// name that starts with it.
FileEntry? matchFile(List<FileEntry> files, String scheduleFile) {
  final want = norm(scheduleFile);
  if (want.isEmpty) return null;
  FileEntry? best;
  for (final f in files) {
    final n = norm(f.name.replaceAll(RegExp(r'\.3mf$', caseSensitive: false), ''));
    if (n == want) return f;
    if (n.startsWith(want) && (best == null || f.name.length < best.name.length)) best = f;
  }
  return best;
}

/// Opens a file with its usual program (Bambu Studio for .3mf).
Future<void> openWithDefaultApp(String path) => Process.start('explorer.exe', [path]);

// ------------------------------------------------------------------ boss

class ShareServer {
  ShareServer({
    required this.key,
    required this.getSchedule,
    required this.putSchedule,
    required this.historyFile,
    required this.fileList,
  });
  final String key;
  final Map<String, dynamic> Function() getSchedule;
  final void Function(Map<String, dynamic>) putSchedule;
  final File Function() historyFile;
  final List<FileEntry> Function() fileList;
  HttpServer? _srv;
  String status = '';

  Future<void> start(int port) async {
    await stop();
    try {
      _srv = await HttpServer.bind(InternetAddress.anyIPv4, port);
      status = 'Sharing on port $port';
      _srv!.listen(_handle, onError: (_) {});
    } catch (e) {
      status = "Couldn't share on port $port: $e";
    }
  }

  Future<void> stop() async {
    await _srv?.close(force: true);
    _srv = null;
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final k = req.headers.value('x-key') ?? req.uri.queryParameters['key'];
      if (req.uri.path == '/ping') {
        _json(res, {'app': 'Printer Display', 'ok': k == key});
        return;
      }
      if (k != key) {
        res.statusCode = HttpStatus.forbidden;
        res.write('wrong key');
        await res.close();
        return;
      }
      switch ('${req.method} ${req.uri.path}') {
        case 'GET /schedule':
          _json(res, getSchedule());
          return;
        case 'PUT /schedule':
          final body = await utf8.decoder.bind(req).join();
          putSchedule(jsonDecode(body) as Map<String, dynamic>);
          _json(res, {'ok': true});
          return;
        case 'GET /history':
          final f = historyFile();
          res.headers.contentType = ContentType.text;
          res.write(f.existsSync() ? f.readAsStringSync() : '');
          await res.close();
          return;
        case 'GET /files':
          _json(res, {'files': [for (final f in fileList()) f.toJson()]});
          return;
        case 'GET /file':
          final name = req.uri.queryParameters['name'] ?? '';
          final f = fileList().where((x) => x.name == name).firstOrNull;
          if (f == null || !File(f.path).existsSync()) {
            res.statusCode = HttpStatus.notFound;
            await res.close();
            return;
          }
          res.headers
            ..contentType = ContentType.binary
            ..contentLength = File(f.path).lengthSync();
          await res.addStream(File(f.path).openRead());
          await res.close();
          return;
      }
      res.statusCode = HttpStatus.notFound;
      await res.close();
    } catch (e) {
      try {
        res.statusCode = HttpStatus.internalServerError;
        res.write('$e');
        await res.close();
      } catch (_) {}
    }
  }

  void _json(HttpResponse res, Object o) {
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(o));
    res.close();
  }
}

// ------------------------------------------------------------------ follower

class ShareClient {
  ShareClient(String address, this.key)
      : base = Uri.parse(address.contains('://') ? address : 'http://${address.contains(':') ? address : '$address:8765'}');
  final Uri base;
  final String key;
  String status = 'Connecting to the boss…';
  bool connected = false;
  List<FileEntry> files = [];

  Map<String, String> get _h => {'x-key': key};
  Uri _u(String path, [Map<String, String>? q]) => base.replace(path: path, queryParameters: q);

  Future<Map<String, dynamic>?> getSchedule() async {
    final r = await http.get(_u('/schedule'), headers: _h).timeout(const Duration(seconds: 6));
    if (r.statusCode == 403) throw const HttpException('the access key is wrong');
    if (r.statusCode != 200) throw HttpException('boss answered ${r.statusCode}');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  Future<void> putSchedule(Map<String, dynamic> d) async {
    final r = await http
        .put(_u('/schedule'), headers: {..._h, 'content-type': 'application/json'}, body: jsonEncode(d))
        .timeout(const Duration(seconds: 6));
    if (r.statusCode != 200) throw HttpException('boss answered ${r.statusCode}');
  }

  Future<String> getHistory() async {
    final r = await http.get(_u('/history'), headers: _h).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw HttpException('boss answered ${r.statusCode}');
    return r.body;
  }

  Future<void> refreshFiles() async {
    final r = await http.get(_u('/files'), headers: _h).timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) return;
    files = [
      for (final f in (jsonDecode(r.body)['files'] as List).cast<Map>())
        FileEntry('${f['name']}', (f['size'] as num?)?.toInt() ?? 0)
    ];
  }

  /// Downloads a .3mf into Downloads\Printer Display and returns where it went.
  Future<String> download(String name) async {
    final home = Platform.environment['USERPROFILE'] ?? Directory.systemTemp.path;
    final dir = Directory('$home${Platform.pathSeparator}Downloads${Platform.pathSeparator}Printer Display')
      ..createSync(recursive: true);
    final out = File('${dir.path}${Platform.pathSeparator}$name');
    final req = http.Request('GET', _u('/file', {'name': name}))..headers.addAll(_h);
    final res = await http.Client().send(req);
    if (res.statusCode != 200) throw HttpException('download failed (${res.statusCode})');
    final sink = out.openWrite();
    await res.stream.pipe(sink);
    return out.path;
  }
}
