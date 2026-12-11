import 'dart:async';
import 'dart:convert';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'serial_link.dart';

/// Liaison BLE avec la carte STM32 (module SPBTLE-RF).
/// Service Nordic UART : RX = téléphone -> carte (write), TX = carte -> téléphone (notify).
class BleSerialLink implements SerialLink {
  static const deviceName = 'BikeTracker';
  static final Guid _service = Guid('6E400001-B5A3-F393-E0A9-E50E24DCCA9E');
  static final Guid _rxUuid = Guid('6E400002-B5A3-F393-E0A9-E50E24DCCA9E');
  static final Guid _txUuid = Guid('6E400003-B5A3-F393-E0A9-E50E24DCCA9E');

  final _lines = StreamController<String>.broadcast();
  final _disconnected = StreamController<void>.broadcast();
  final Map<String, BluetoothDevice> _found = {};

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rx;
  StreamSubscription<List<int>>? _notifSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  String _buf = '';

  @override
  Stream<String> get lines => _lines.stream;

  @override
  Stream<void> get disconnected => _disconnected.stream;

  @override
  bool get isConnected => _rx != null && (_device?.isConnected ?? false);

  @override
  Future<bool> ensureReady() async {
    if (!await FlutterBluePlus.isSupported) return false;
    if (FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on) {
      return true;
    }
    try {
      await FlutterBluePlus.turnOn(); // Android : demande d'activation
    } catch (_) {
      return false;
    }
    return FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on;
  }

  /// En BLE il n'y a pas d'appareils "associés" : on lance un scan de 5 s.
  @override
  Future<List<PairedDevice>> pairedDevices() async {
    _found.clear();
    final sub = FlutterBluePlus.onScanResults.listen((results) {
      for (final r in results) {
        _found[r.device.remoteId.str] = r.device;
      }
    });
    try {
      await FlutterBluePlus.startScan(
        withNames: [deviceName],
        timeout: const Duration(seconds: 5),
      );
      await FlutterBluePlus.isScanning.where((s) => s == false).first;
    } finally {
      await sub.cancel();
    }
    return [
      for (final e in _found.entries)
        PairedDevice(
          e.value.platformName.isEmpty ? deviceName : e.value.platformName,
          e.key,
        ),
    ];
  }

  @override
  Future<void> connect(String address) async {
    await disconnect();
    final device = _found[address] ?? BluetoothDevice.fromId(address);

    // Si le compilateur refuse "license" (flutter_blue_plus 1.x), supprimez ce paramètre.
    await device.connect(
      license: License.free,
      timeout: const Duration(seconds: 15),
      autoConnect: false,
    );
    _device = device;

    _connSub = device.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected) _onDone();
    });

    final services = await device.discoverServices();
    for (final s in services) {
      if (s.uuid != _service) continue;
      for (final c in s.characteristics) {
        if (c.uuid == _rxUuid) _rx = c;
        if (c.uuid == _txUuid) {
          await c.setNotifyValue(true);
          _notifSub = c.onValueReceived.listen(_onData);
        }
      }
    }
    if (_rx == null) {
      await disconnect();
      throw Exception('Service BikeTracker introuvable');
    }
  }

  // La carte envoie des morceaux de 20 octets : on recolle jusqu'au '\n'.
  void _onData(List<int> data) {
    _buf += utf8.decode(data, allowMalformed: true);
    int i;
    while ((i = _buf.indexOf('\n')) >= 0) {
      final line = _buf.substring(0, i).trim();
      _buf = _buf.substring(i + 1);
      if (line.isNotEmpty) _lines.add(line);
    }
  }

  void _onDone() {
    _cleanup();
    _disconnected.add(null);
  }

  void _cleanup() {
    _notifSub?.cancel();
    _connSub?.cancel();
    _notifSub = null;
    _connSub = null;
    _rx = null;
    _device = null;
    _buf = '';
  }

  @override
  Future<void> send(String command) async {
    final rx = _rx;
    if (rx == null) throw StateError('Non connecté');
    await rx.write(utf8.encode(command), withoutResponse: true);
  }

  @override
  Future<void> disconnect() async {
    final device = _device;
    _cleanup();
    await device?.disconnect();
  }
}
