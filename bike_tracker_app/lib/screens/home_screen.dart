import 'package:flutter/material.dart';

import '../models/tracker_message.dart';
import '../models/trip.dart';
import '../services/ble_serial_link.dart';
import '../services/serial_link.dart';
import '../services/tracker_controller.dart';
import '../widgets/track_map.dart';
import 'history_screen.dart';
import 'live_map_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final TrackerController c = TrackerController(BleSerialLink());

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- actions

  Future<void> _pickDevice() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final devices = await c.loadDevices();
      if (!mounted) return;
      final chosen = await showModalBottomSheet<PairedDevice>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Cartes BikeTracker',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                if (devices.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Aucune carte trouvée. Vérifiez que la carte est alimentée '
                      'et que la localisation du téléphone est activée, puis réessayez.',
                    ),
                  ),
                for (final d in devices)
                  ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.pedal_bike)),
                    title: Text(d.name),
                    subtitle: Text(d.address),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.pop(ctx, d),
                  ),
              ],
            ),
          ),
        ),
      );
      if (chosen != null) await c.connect(chosen);
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> _confirmReset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.delete_forever),
        title: const Text('Vider la mémoire ?'),
        content: const Text(
          'Tous les points stockés dans la flash de la carte seront effacés, '
          'même ceux qui n\'ont pas été synchronisés. '
          'L\'opération dure environ 5 secondes.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Vider'),
          ),
        ],
      ),
    );
    if (ok == true) await c.requestClear();
  }

  Future<void> _confirmClearLocal() async {
    final lost = c.localPending;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.delete_sweep),
        title: const Text('Vider la base du téléphone ?'),
        content: Text(
          'Tous les points enregistrés dans le téléphone seront supprimés'
          '${lost > 0 ? ' ($lost n\'ont pas encore été envoyés vers Firebase et seront perdus)' : ''}. '
          'La mémoire de la carte n\'est pas touchée.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Vider'),
          ),
        ],
      ),
    );
    if (ok == true) await c.clearLocal();
  }

  void _openHistory() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const HistoryScreen()),
    );
  }

  // ---------------------------------------------------------------- helpers

  String _two(int n) => n.toString().padLeft(2, '0');

  // ---------------------------------------------------------------- widgets

  Widget _connectionCard(bool connected) {
    final cs = Theme.of(context).colorScheme;
    final busy = c.status == LinkStatus.connecting || c.scanning;

    final title = switch (c.status) {
      LinkStatus.connected => 'Connecté',
      LinkStatus.connecting => 'Connexion en cours…',
      LinkStatus.disconnected => c.scanning ? 'Recherche…' : 'Déconnecté',
    };
    final subtitle = connected
        ? (c.deviceName ?? 'BikeTracker')
        : (c.error ?? 'Appuyez sur Connecter pour chercher la carte');

    return Card(
      elevation: 0,
      color: connected ? cs.primaryContainer : cs.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(
              radius: 24,
              backgroundColor: connected ? cs.primary : cs.outline,
              child: busy
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: Colors.white,
                      ),
                    )
                  : Icon(
                      connected
                          ? Icons.bluetooth_connected
                          : Icons.bluetooth_disabled,
                      color: Colors.white,
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: (!connected && c.error != null)
                          ? cs.error
                          : cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: busy ? null : (connected ? c.disconnect : _pickDevice),
              child: Text(connected ? 'Déconnecter' : 'Connecter'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _message(IconData icon, String text) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Icon(icon, size: 40, color: cs.outline),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  Widget _speedCard(GpsPoint p) {
    final cs = Theme.of(context).colorScheme;
    final t = p.local;
    return Card(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [cs.primary, cs.tertiary],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Column(
          children: [
            Text(
              p.speedKmh.toStringAsFixed(1),
              style: const TextStyle(
                fontSize: 64,
                fontWeight: FontWeight.w800,
                color: Colors.white,
                height: 1,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'km/h',
              style: TextStyle(fontSize: 18, color: Colors.white70),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.schedule, size: 16, color: Colors.white),
                  const SizedBox(width: 6),
                  Text(
                    '${_two(t.day)}/${_two(t.month)}/${t.year}  '
                    '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}',
                    style: const TextStyle(color: Colors.white),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(IconData icon, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(icon, color: cs.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      value,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statsGrid(GpsPoint p) {
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 2.3,
      children: [
        _tile(Icons.route, 'Distance', '${p.distanceKm.toStringAsFixed(3)} km'),
        _tile(
          Icons.satellite_alt,
          'Satellites',
          p.satellites?.toString() ?? '—',
        ),
        _tile(Icons.my_location, 'Latitude', p.lat.toStringAsFixed(6)),
        _tile(Icons.explore, 'Longitude', p.lon.toStringAsFixed(6)),
      ],
    );
  }

  void _openLiveMap() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => LiveMapScreen(controller: c)),
    );
  }

  Widget _trackCard() {
    final cs = Theme.of(context).colorScheme;
    final path = TrackPath.from([
      for (final g in c.track) TrackPoint.fromGps(g),
    ]);
    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.map, color: cs.primary),
                const SizedBox(width: 8),
                Text(
                  'Trajet en direct',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const Spacer(),
                Text(
                  '${c.track.length} pts',
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
                IconButton(
                  tooltip: 'Plein écran',
                  icon: const Icon(Icons.open_in_full),
                  onPressed: _openLiveMap,
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(
                height: 280,
                width: double.infinity,
                // Aperçu non interactif : un tap ouvre la carte plein écran,
                // et la page peut toujours défiler avec le doigt.
                child: GestureDetector(
                  onTap: _openLiveMap,
                  child: AbsorbPointer(
                    child: TrackMap(
                      path: path,
                      live: true,
                      interactive: false,
                      showControls: false,
                      showLegend: false,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _memoryCard(bool connected) {
    final cs = Theme.of(context).colorScheme;
    final enabled = connected && !c.syncing;
    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.memory, color: cs.primary),
                const SizedBox(width: 8),
                Text(
                  'Mémoire de la carte',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              c.pending == null ? '—' : '${c.pending}',
              style: Theme.of(context).textTheme.displaySmall
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            Text(
              'points en attente d\'envoi',
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: enabled ? c.requestCount : null,
                    icon: const Icon(Icons.refresh),
                    label: const Text('COUNT'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: cs.error,
                      foregroundColor: cs.onError,
                    ),
                    onPressed: enabled ? _confirmReset : null,
                    icon: const Icon(Icons.delete_forever),
                    label: const Text('Reset'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _syncCard(bool connected) {
    final cs = Theme.of(context).colorScheme;

    Widget chip(IconData icon, String text, {bool ok = true}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: ok ? cs.primaryContainer : cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 16,
            color: ok ? cs.onPrimaryContainer : cs.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(
              fontSize: 13,
              color: ok ? cs.onPrimaryContainer : cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );

    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.storage, color: cs.primary),
                const SizedBox(width: 8),
                Text(
                  'Données du téléphone',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                chip(
                  Icons.save,
                  '${c.localPending} à envoyer',
                  ok: c.localPending == 0,
                ),
                chip(
                  c.online ? Icons.wifi : Icons.wifi_off,
                  c.online ? 'Wi-Fi connecté' : 'Hors Wi-Fi',
                  ok: c.online,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Les points reçus de la carte sont enregistrés dans le téléphone '
              '(SQLite), puis envoyés automatiquement vers Firebase dès que le '
              'Wi-Fi est disponible.',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 14),

            // 1) carte -> téléphone
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: connected && !c.syncing ? c.syncFromBoard : null,
                icon: const Icon(Icons.download),
                label: Text(
                  c.syncing ? 'Récupération…' : 'Récupérer depuis la carte',
                ),
              ),
            ),
            if (c.syncing) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
            ],
            if (c.syncMessage != null) ...[
              const SizedBox(height: 6),
              Text(
                c.syncMessage!,
                style: TextStyle(
                  fontSize: 13,
                  color: c.syncFailed ? cs.error : cs.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 12),

            // 2) téléphone -> Firebase
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: !c.uploading && c.localPending > 0
                    ? () => c.uploadPending(force: true)
                    : null,
                icon: const Icon(Icons.cloud_upload),
                label: Text(
                  c.uploading ? 'Envoi…' : 'Envoyer vers Firebase maintenant',
                ),
              ),
            ),
            if (c.uploading) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
            ],
            if (c.uploadMessage != null) ...[
              const SizedBox(height: 6),
              Text(
                c.uploadMessage!,
                style: TextStyle(
                  fontSize: 13,
                  color: c.uploadFailed ? cs.error : cs.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _openHistory,
                icon: const Icon(Icons.history),
                label: const Text('Voir l\'historique des trajets'),
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                onPressed: c.uploading ? null : _confirmClearLocal,
                style: TextButton.styleFrom(foregroundColor: cs.error),
                icon: const Icon(Icons.delete_sweep),
                label: const Text('Vider la base du téléphone'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rawFrames() {
    return Card(
      elevation: 0,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: ExpansionTile(
        shape: const Border(),
        leading: const Icon(Icons.terminal),
        title: Text('Trames brutes (${c.log.length})'),
        children: [
          for (final l in c.log.reversed.take(15))
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 2,
                ),
                child: Text(
                  l,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final connected = c.status == LinkStatus.connected;
        final p = c.last;

        final List<Widget> gps;
        if (!connected) {
          gps = [
            _message(
              Icons.bluetooth_searching,
              'Connectez-vous à BikeTracker pour recevoir les données.',
            ),
          ];
        } else if (c.fix == null) {
          gps = [
            _message(Icons.hourglass_top, 'En attente des premières données…'),
          ];
        } else if (c.fix == false || p == null) {
          gps = [
            _message(
              Icons.satellite_alt,
              'Pas de fix GPS : le module cherche des satellites.\n'
              'Placez le capteur à l\'extérieur, ciel dégagé.',
            ),
          ];
        } else {
          gps = [_speedCard(p), const SizedBox(height: 8), _statsGrid(p)];
        }

        return Scaffold(
          appBar: AppBar(
            centerTitle: false,
            title: const Row(
              children: [
                Icon(Icons.pedal_bike),
                SizedBox(width: 10),
                Text(
                  'Bike Tracker',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: 'Historique',
                icon: const Icon(Icons.history),
                onPressed: _openHistory,
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _connectionCard(connected),
              const SizedBox(height: 12),
              ...gps,
              const SizedBox(height: 12),
              _trackCard(),
              const SizedBox(height: 12),
              _memoryCard(connected),
              const SizedBox(height: 12),
              _syncCard(connected),
              const SizedBox(height: 12),
              _rawFrames(),
            ],
          ),
        );
      },
    );
  }
}
