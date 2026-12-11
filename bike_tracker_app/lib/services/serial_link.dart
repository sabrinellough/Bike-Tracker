class PairedDevice {
  final String name;
  final String address;
  const PairedDevice(this.name, this.address);
}

abstract class SerialLink {
  /// Une ligne complète reçue du STM32 (déjà découpée sur '\n').
  Stream<String> get lines;

  /// Émet quand la liaison est perdue (hors portée, module éteint...).
  Stream<void> get disconnected;

  bool get isConnected;

  /// Permissions + activation du Bluetooth. false si refusé.
  Future<bool> ensureReady();

  Future<List<PairedDevice>> pairedDevices();
  Future<void> connect(String address);

  /// Envoie la commande suivie de '\n'.
  Future<void> send(String command);

  Future<void> disconnect();
}
