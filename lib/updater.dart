// Updates the app from the "latest" release on GitHub: checks, downloads, swaps the files
// once the app has closed, and starts it again.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;

/// Set by the build: --dart-define=BUILD_NUMBER=<GitHub run number>
const buildNumber = int.fromEnvironment('BUILD_NUMBER', defaultValue: 0);
const repo = 'luke9347/Print-Display';

class UpdateInfo {
  UpdateInfo(this.build, this.url, this.size);
  final int build, size;
  final String url;
}

/// The newer build on GitHub, or null if this one is up to date.
Future<UpdateInfo?> checkForUpdate() async {
  final r = await http.get(Uri.parse('https://api.github.com/repos/$repo/releases/tags/latest'),
      headers: {'Accept': 'application/vnd.github+json', 'User-Agent': 'PrinterDisplay'}).timeout(
      const Duration(seconds: 20));
  if (r.statusCode != 200) throw HttpException('GitHub answered ${r.statusCode}');
  final d = jsonDecode(r.body) as Map;
  final m = RegExp(r'build:(\d+)').firstMatch('${d['body'] ?? ''}');
  if (m == null) return null;
  final remote = int.parse(m.group(1)!);
  final asset = (d['assets'] as List).cast<Map>().firstWhere(
      (a) => '${a['name']}'.toLowerCase().endsWith('.zip'),
      orElse: () => const {});
  if (asset.isEmpty || remote <= buildNumber) return null;
  return UpdateInfo(remote, '${asset['browser_download_url']}', (asset['size'] as num?)?.toInt() ?? 0);
}

/// The folder the app runs from must be writable (not Program Files).
Directory get installDir => File(Platform.resolvedExecutable).parent;

bool canUpdateInPlace() {
  try {
    final t = File('${installDir.path}${Platform.pathSeparator}.write-test');
    t.writeAsStringSync('x');
    t.deleteSync();
    return true;
  } catch (_) {
    return false;
  }
}

/// Downloads the update and swaps the files itself: Windows lets a running program's files be
/// renamed, so each old file becomes "<name>.old", the new one is written in its place, and the
/// new version is started. No scripts (antivirus tends to block hidden PowerShell). If anything
/// fails, the old files are put back.
Future<void> downloadAndInstall(UpdateInfo u, void Function(double progress) onProgress) async {
  final sep = Platform.pathSeparator;
  final tmp = Directory('${Directory.systemTemp.path}${sep}PrinterDisplayUpdate');
  if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  tmp.createSync(recursive: true);
  final zip = File('${tmp.path}${sep}update.zip');
  final client = http.Client();
  try {
    final res = await client.send(http.Request('GET', Uri.parse(u.url))..headers['User-Agent'] = 'PrinterDisplay');
    if (res.statusCode != 200) throw HttpException('Download failed (${res.statusCode})');
    final total = res.contentLength ?? u.size;
    var got = 0;
    final sink = zip.openWrite();
    await for (final chunk in res.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) onProgress(got / total);
    }
    await sink.close();
  } finally {
    client.close();
  }

  final archive = ZipDecoder().decodeBytes(await zip.readAsBytes());
  if (!archive.files.any((f) => f.name.toLowerCase().endsWith('printer_display.exe'))) {
    throw const FileSystemException('The download is not a Printer Display build');
  }
  final dest = installDir.path;
  final moved = <File, File>{}; // new path -> where the old file went
  final written = <File>[];
  try {
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final target = File('$dest$sep${f.name.replaceAll('/', sep).replaceAll('\\', sep)}');
      target.parent.createSync(recursive: true);
      if (target.existsSync()) {
        var old = File('${target.path}.old');
        if (old.existsSync()) {
          try {
            old.deleteSync();
          } catch (_) {
            old = File('${target.path}.${DateTime.now().millisecondsSinceEpoch}.old');
          }
        }
        target.renameSync(old.path);
        moved[target] = old;
      }
      target.writeAsBytesSync(f.content as List<int>, flush: true);
      written.add(target);
    }
  } catch (e) {
    // put everything back the way it was
    for (final w in written) {
      try {
        w.deleteSync();
      } catch (_) {}
    }
    moved.forEach((target, old) {
      try {
        old.renameSync(target.path);
      } catch (_) {}
    });
    rethrow;
  }
  await Process.start(Platform.resolvedExecutable, ['--after-update'],
      workingDirectory: dest, mode: ProcessStartMode.detached);
  exit(0);
}

/// At start-up: removes the old files left from the last update (they're free once the old
/// version has closed). Returns true if this start is right after an update.
Future<bool> finishUpdate(List<String> args) async {
  final after = args.contains('--after-update');
  if (after) await Future.delayed(const Duration(seconds: 2)); // let the old version close
  try {
    for (final e in installDir.listSync(recursive: true)) {
      if (e is File && e.path.endsWith('.old')) {
        try {
          e.deleteSync();
        } catch (_) {}
      }
    }
  } catch (_) {}
  return after;
}
