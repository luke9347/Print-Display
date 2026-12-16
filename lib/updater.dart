// Updates the app from the "latest" release on GitHub: checks, downloads, swaps the files
// once the app has closed, and starts it again.
import 'dart:convert';
import 'dart:io';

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

/// Downloads the update, then hands over to a small PowerShell script that waits for this app
/// to close, copies the new files over the old ones and starts the app again.
Future<void> downloadAndInstall(UpdateInfo u, void Function(double progress) onProgress) async {
  final tmp = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}PrinterDisplayUpdate');
  if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  tmp.createSync(recursive: true);
  final zip = File('${tmp.path}${Platform.pathSeparator}update.zip');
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
  final dest = installDir.path;
  final exe = Platform.resolvedExecutable;
  final script = File('${tmp.path}${Platform.pathSeparator}update.ps1');
  script.writeAsStringSync('''
\$ErrorActionPreference = "Stop"
Wait-Process -Id $pid -Timeout 60 -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1
\$x = Join-Path "${tmp.path}" "files"
Expand-Archive -LiteralPath "${zip.path}" -DestinationPath \$x -Force
Copy-Item -Path (Join-Path \$x "*") -Destination "$dest" -Recurse -Force
Start-Process -FilePath "$exe"
''');
  await Process.start('powershell',
      ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', script.path],
      mode: ProcessStartMode.detached);
  exit(0);
}
