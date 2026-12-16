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
  final log = '${tmp.path}${Platform.pathSeparator}update.log';
  final script = File('${tmp.path}${Platform.pathSeparator}update.ps1');
  // Unzips first, waits for this app to close, copies with retries (Windows can hold files a
  // few seconds after exit), and ALWAYS starts the app again, even if the copy failed.
  script.writeAsStringSync("""
Start-Transcript -Path '$log' -Force | Out-Null
\$ok = \$false
try {
  \$x = Join-Path '${tmp.path}' 'files'
  Expand-Archive -LiteralPath '${zip.path}' -DestinationPath \$x -Force -ErrorAction Stop
  \$src = Split-Path -Parent (Get-ChildItem -Path \$x -Recurse -Filter 'printer_display.exe' | Select-Object -First 1).FullName
  Write-Output "Unzipped to \$src"
  Wait-Process -Id $pid -Timeout 60 -ErrorAction SilentlyContinue
  Get-Process printer_display -ErrorAction SilentlyContinue | Where-Object { \$_.Path -eq '$exe' } | Stop-Process -Force -ErrorAction SilentlyContinue
  robocopy "\$src" '$dest' /E /R:30 /W:1 /NP /NFL /NDL | Write-Output
  \$code = \$LASTEXITCODE
  \$ok = \$code -lt 8
  if (-not \$ok) { Write-Output "UPDATE FAILED: robocopy code \$code (files locked or no permission)" }
} catch {
  Write-Output "UPDATE FAILED: \$(\$_.Exception.Message)"
} finally {
  if (\$ok) { Write-Output 'UPDATE OK' } else { Write-Output 'UPDATE FAILED' }
  Stop-Transcript | Out-Null
  Start-Process -FilePath '$exe' -WorkingDirectory '$dest'
}
""");
  final ps = '${Platform.environment['SystemRoot'] ?? r'C:\Windows'}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
  await Process.start(
      ps, ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', script.path],
      mode: ProcessStartMode.detached);
  await Future.delayed(const Duration(milliseconds: 800)); // let the script start before closing
  exit(0);
}

/// After a restart: what the last update attempt reported, or null if there was none.
String? lastUpdateResult() {
  try {
    final f = File('${Directory.systemTemp.path}${Platform.pathSeparator}PrinterDisplayUpdate${Platform.pathSeparator}update.log');
    if (!f.existsSync()) return null;
    final t = f.readAsStringSync();
    final seen = File('${f.path}.seen');
    if (seen.existsSync() && seen.readAsStringSync() == '${f.lastModifiedSync()}') return null;
    seen.writeAsStringSync('${f.lastModifiedSync()}');
    if (t.contains('UPDATE OK')) return null;
    final err = RegExp(r'(UPDATE FAILED: .*|Try \d+ : .*)').allMatches(t).map((m) => m.group(0)).lastOrNull;
    return "The last update didn't install (${err ?? 'unknown error'}). Log: ${f.path}";
  } catch (_) {
    return null;
  }
}
