// One Bambu printer: its MQTT connection and the status it reports.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

/// Model codes the printers report.
const modelNames = {
  'C11': 'P1P', 'C12': 'P1S', 'N1': 'A1 mini', 'N2S': 'A1',
  'BL-P001': 'X1 Carbon', 'BL-P002': 'X1', 'C13': 'X1E',
  'O1D': 'H2D', 'O1C': 'H2C', 'O1C2': 'H2C', 'N6': 'X2D',
};

/// P1 and A1 printers send camera pictures on port 6000; the rest send RTSPS video on 322.
const jpegModels = {'C11', 'C12', 'N1', 'N2S'};

class Printer extends ChangeNotifier {
  Printer({required this.serial, required this.name, required this.model, required this.ip, required this.code});

  final String serial;
  String name, model, ip, code;

  Map<String, dynamic> data = {};
  String kind = 'connecting'; // connecting | ok | offline | bad_code | refused
  String problem = 'Connecting';
  DateTime? lastReport;

  MqttServerClient? _client;
  bool _stopped = false;
  bool _connecting = false;
  Timer? _retry;

  bool get connected => kind == 'ok';
  bool get jpegCamera => jpegModels.contains(model);
  String get modelName => modelNames[model] ?? model;
  String get rtspUrl => 'rtsps://bblp:${Uri.encodeComponent(code)}@$ip:322/streaming/live/1';

  void start() {
    _stopped = false;
    _connect();
  }

  void stop() {
    _stopped = true;
    _retry?.cancel();
    _client?.disconnect();
  }

  /// Change address or access code and connect again.
  void update({String? newIp, String? newCode}) {
    if (newIp != null) ip = newIp;
    if (newCode != null) code = newCode;
    _client?.disconnect();
    _retry?.cancel();
    _connect();
  }

  Future<void> _connect() async {
    if (_stopped || _connecting) return;
    _connecting = true;
    final id = 'pd-${serial.substring(serial.length > 4 ? serial.length - 4 : 0)}-'
        '${DateTime.now().millisecondsSinceEpoch % 100000}';
    final c = MqttServerClient.withPort(ip, id, 8883)
      ..secure = true
      ..securityContext = SecurityContext(withTrustedRoots: true)
      ..onBadCertificate = ((dynamic cert) => true) // printers use self-signed certificates
      ..keepAlivePeriod = 30
      ..connectTimeoutPeriod = 8000
      ..autoReconnect = false
      ..logging(on: false)
      ..setProtocolV311();
    c.connectionMessage = MqttConnectMessage().withClientIdentifier(id).authenticateAs('bblp', code).startClean();
    c.onDisconnected = () {
      if (kind == 'ok') {
        kind = 'offline';
        problem = 'Printer is off or unreachable';
        data = {};
        notifyListeners();
      }
      _scheduleRetry(10);
    };
    _client = c;
    try {
      await c.connect();
    } catch (_) {
      // handled below from the connection status
    }
    _connecting = false;
    final status = c.connectionStatus;
    if (status?.state != MqttConnectionState.connected) {
      final rc = status?.returnCode;
      if (rc == MqttConnectReturnCode.badUsernameOrPassword || rc == MqttConnectReturnCode.notAuthorized) {
        kind = 'bad_code';
        problem = 'Access code rejected';
        _scheduleRetry(60);
      } else {
        kind = 'offline';
        problem = 'Printer is off or unreachable';
        _scheduleRetry(10);
      }
      notifyListeners();
      return;
    }
    kind = 'ok';
    problem = 'Waiting for data';
    notifyListeners();
    c.subscribe('device/$serial/report', MqttQos.atMostOnce);
    c.updates?.listen(_onMessages);
    _pushAll();
  }

  void _scheduleRetry(int seconds) {
    if (_stopped) return;
    _retry?.cancel();
    _retry = Timer(Duration(seconds: seconds), _connect);
  }

  void _pushAll() {
    final c = _client;
    if (c == null || c.connectionStatus?.state != MqttConnectionState.connected) return;
    final b = MqttClientPayloadBuilder()
      ..addString(jsonEncode({'pushing': {'sequence_id': '0', 'command': 'pushall'}}));
    c.publishMessage('device/$serial/request', MqttQos.atMostOnce, b.payload!);
  }

  void _onMessages(List<MqttReceivedMessage<MqttMessage>> messages) {
    for (final m in messages) {
      final msg = m.payload;
      if (msg is! MqttPublishMessage) continue;
      try {
        final whole = jsonDecode(utf8.decode(msg.payload.message, allowMalformed: true));
        final report = whole is Map ? whole['print'] : null;
        if (report is Map) {
          _deepMerge(data, Map<String, dynamic>.from(report));
          lastReport = DateTime.now();
          problem = '';
          notifyListeners();
        }
      } catch (_) {}
    }
  }

  /// The P1S only sends what changed, so fold each message into what we have.
  static void _deepMerge(Map<String, dynamic> old, Map<String, dynamic> add) {
    add.forEach((k, v) {
      if (v is Map && old[k] is Map) {
        _deepMerge(old[k] as Map<String, dynamic>, Map<String, dynamic>.from(v));
      } else {
        old[k] = v is Map ? Map<String, dynamic>.from(v) : v;
      }
    });
  }

  // ---------------------------------------------------------------- derived status

  String get rawState => '${data['gcode_state'] ?? ''}'.toUpperCase();

  /// printing | paused | done | failed | idle | offline | waiting
  String get state {
    if (!connected) return 'offline';
    if (!data.containsKey('gcode_state')) return 'waiting';
    switch (rawState) {
      case 'RUNNING':
      case 'PREPARE':
      case 'SLICING':
        return 'printing';
      case 'PAUSE':
        return 'paused';
      case 'FINISH':
        return 'done';
      case 'FAILED':
        return 'failed';
      default:
        return 'idle';
    }
  }

  String get label {
    switch (kind) {
      case 'bad_code':
        return 'Access code rejected';
      case 'connecting':
        return 'Connecting';
      case 'offline':
        return 'Offline';
    }
    switch (rawState) {
      case 'RUNNING':
        return 'Printing';
      case 'PREPARE':
        return 'Preparing';
      case 'SLICING':
        return 'Slicing';
      case 'PAUSE':
        return 'Paused';
      case 'FINISH':
        return 'Succeeded';
      case 'FAILED':
        return 'Failed or cancelled';
      case 'IDLE':
        return 'No print';
    }
    return data.containsKey('gcode_state') ? rawState : 'Waiting for data';
  }

  int? _int(dynamic v) => v == null ? null : (v is num ? v.round() : int.tryParse('$v'));

  int? get percent => state == 'done' ? 100 : (state == 'idle' ? null : _int(data['mc_percent']));
  int? get minutesLeft => (state == 'printing' || state == 'paused') ? _int(data['mc_remaining_time']) : null;
  String get job => state == 'idle' || state == 'offline' ? '' : '${data['subtask_name'] ?? ''}';
  int? get layer => _int(data['layer_num']);
  int? get layers {
    final v = _int(data['total_layer_num']);
    return v == 0 ? null : v;
  }

  /// H2-series printers pack target and current temperature in one number.
  static int _low16(dynamic v) => (v is num ? v.round() : int.tryParse('$v') ?? 0) & 0xFFFF;

  List<(String, int)> get temps {
    final out = <(String, int)>[];
    final dev = data['device'] is Map ? data['device'] as Map : const {};
    try {
      final ex = (dev['extruder']?['info'] as List?)?.whereType<Map>().toList();
      if (ex != null && ex.length == 2) {
        ex.sort((a, b) => (b['id'] as num).compareTo(a['id'] as num)); // id 1 = left
        out.add(('Left nozzle', _low16(ex[0]['temp'])));
        out.add(('Right nozzle', _low16(ex[1]['temp'])));
      }
    } catch (_) {}
    if (out.isEmpty && data['nozzle_temper'] != null) {
      out.add(('Nozzle', (data['nozzle_temper'] as num).round()));
    }
    int? section(String n) {
      try {
        final t = dev[n]?['info']?['temp'];
        return t == null ? null : _low16(t);
      } catch (_) {
        return null;
      }
    }

    final bed = section('bed') ?? (data['bed_temper'] is num ? (data['bed_temper'] as num).round() : null);
    if (bed != null) out.add(('Bed', bed));
    final chamber = section('ctc');
    if (chamber != null) out.add(('Chamber', chamber));
    return out;
  }
}

/// Try an access code once. Returns "ok", "wrong" or "unreachable".
Future<String> checkCode(String ip, String serial, String code) async {
  final id = 'pd-check-${DateTime.now().millisecondsSinceEpoch % 100000}';
  final c = MqttServerClient.withPort(ip, id, 8883)
    ..secure = true
    ..securityContext = SecurityContext(withTrustedRoots: true)
    ..onBadCertificate = ((dynamic cert) => true)
    ..connectTimeoutPeriod = 8000
    ..logging(on: false)
    ..setProtocolV311();
  c.connectionMessage = MqttConnectMessage().withClientIdentifier(id).authenticateAs('bblp', code).startClean();
  try {
    await c.connect();
  } catch (_) {}
  final s = c.connectionStatus;
  c.disconnect();
  if (s?.state == MqttConnectionState.connected) return 'ok';
  if (s?.returnCode == MqttConnectReturnCode.badUsernameOrPassword ||
      s?.returnCode == MqttConnectReturnCode.notAuthorized) {
    return 'wrong';
  }
  return 'unreachable';
}
