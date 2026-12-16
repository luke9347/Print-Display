// Bambu printers announce themselves on the network every few seconds (SSDP NOTIFY).
import 'dart:convert';
import 'dart:io';

class Found {
  Found(this.serial, this.ip, this.name, this.model);
  final String serial;
  String ip, name, model;
}

class Discovery {
  Discovery(this.onFound);
  final void Function(Found) onFound;
  final List<RawDatagramSocket> _sockets = [];

  Future<void> start() async {
    for (final port in [2021, 1990]) {
      try {
        final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port, reuseAddress: true);
        try {
          s.joinMulticast(InternetAddress('239.255.255.250'));
        } catch (_) {}
        s.listen((e) {
          if (e != RawSocketEvent.read) return;
          final d = s.receive();
          if (d == null) return;
          final f = parse(utf8.decode(d.data, allowMalformed: true), d.address.address);
          if (f != null) onFound(f);
        });
        _sockets.add(s);
      } catch (_) {
        // port busy (another program is listening): skip it
      }
    }
  }

  void stop() {
    for (final s in _sockets) {
      s.close();
    }
    _sockets.clear();
  }

  static Found? parse(String text, String senderIp) {
    if (!text.contains('urn:bambulab-com:device:3dprinter')) return null;
    final h = <String, String>{};
    for (final line in const LineSplitter().convert(text).skip(1)) {
      final i = line.indexOf(':');
      if (i > 0) h[line.substring(0, i).trim().toLowerCase()] = line.substring(i + 1).trim();
    }
    final serial = (h['usn'] ?? '').toUpperCase();
    if (!RegExp(r'^[A-Z0-9]{8,32}$').hasMatch(serial)) return null;
    final model = h['devmodel.bambu.com'] ?? '';
    final name = h['devname.bambu.com'] ?? serial;
    return Found(serial, senderIp, name.length > 40 ? name.substring(0, 40) : name, model);
  }
}
