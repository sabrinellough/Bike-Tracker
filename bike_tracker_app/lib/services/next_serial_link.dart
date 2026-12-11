import 'dart:async';

import 'package:bluetooth_serial_next/bluetooth_serial_next.dart';

import 'serial_link.dart';

class NextSerialLink implements SerialLink {
  final _bt = BluetoothSerial.instance;
  final _lines = StreamController<String>.broadcast();
  final _disconnected = StreamController<void>.broadcast();
  StreamSubscription<String>? _sub;
  Future<void> Function(String)? _write;
  Future<void> Function()? _close;
  bool Function()? _isOpen;

  @override
  Stream<String> get lines => _lines.stream;

  @override
  Stream<void> get disconnected => _disconnected.stream;

  @override
  bool get isConnected => _isOpen?.call() ?? false;

  @override
  Future<bool> ensureReady() async {
    if (!await _bt.requestPermissions()) return false;
    return await _bt.requestEnable();
  }

  @override
  Future<List<PairedDevice>> pairedDevices() async {
    final devices = await _bt.bondedDevices();
    return [
      for (final d in devices) PairedDevice(d.name ?? d.address, d.address),
    ];
  }

  @override
  Future<void> connect(String address) async {
    await disconnect();
    final port = await _bt.open(address);
    _write = port.writeText;
    _close = port.close;
    _isOpen = () => port.isOpen;
    _sub = port.lines().listen(
      _lines.add,
      onError: (_) => _onDone(),
      onDone: _onDone,
    );
  }

  void _onDone() {
    _sub = null;
    _write = null;
    _close = null;
    _isOpen = null;
    _disconnected.add(null);
  }

  @override
  Future<void> send(String command) async {
    final write = _write;
    if (write == null) throw StateError('Non connecté');
    await write('$command\n');
  }

  @override
  Future<void> disconnect() async {
    await _sub?.cancel();
    _sub = null;
    final close = _close;
    _write = null;
    _close = null;
    _isOpen = null;
    await close?.call();
  }
}
