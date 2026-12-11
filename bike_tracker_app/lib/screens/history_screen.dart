import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

import '../models/trip.dart';
import '../services/cloud_service.dart';
import '../services/local_db.dart';
import 'trip_map_screen.dart';

class _HistoryData {
  final List<Trip> trips;
  final bool cloudOk; // false = Firebase injoignable : seules les données locales sont affichées
  const _HistoryData(this.trips, this.cloudOk);
}

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final _cloud = CloudService();
  late Future<_HistoryData> _future = _load();

  /// Données du téléphone (SQLite) + données de Firebase, fusionnées par heure.
  /// L'historique reste donc consultable sans internet.
  Future<_HistoryData> _load() async {
    final local = await LocalDb.instance.allPoints();

    var cloudOk = false;
    var cloud = <TrackPoint>[];
    try {
      final net = await Connectivity().checkConnectivity();
      final hasNetwork = net.any((r) => r != ConnectivityResult.none);
      if (hasNetwork) {
        cloud = await _cloud.loadPoints();
        cloudOk = true;
      }
    } catch (_) {
      cloudOk = false;
    }

    final byTime = <int, TrackPoint>{};
    for (final p in local) {
      byTime[p.t.millisecondsSinceEpoch ~/ 1000] = p;
    }
    for (final p in cloud) {
      byTime[p.t.millisecondsSinceEpoch ~/ 1000] = p;
    }
    return _HistoryData(Trip.group(byTime.values.toList()), cloudOk);
  }

  Future<void> _refresh() async {
    final f = _load();
    setState(() => _future = f);
    try {
      await f;
    } catch (_) {
      // l'erreur est affichée par le FutureBuilder
    }
  }

  Widget _offlineBanner(ColorScheme cs) => Card(
    elevation: 0,
    color: cs.secondaryContainer,
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Icon(Icons.cloud_off, color: cs.onSecondaryContainer),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Hors ligne : seuls les trajets enregistrés dans le téléphone sont affichés.',
              style: TextStyle(color: cs.onSecondaryContainer),
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Historique des trajets',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
      ),
      body: FutureBuilder<_HistoryData>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline, size: 48, color: cs.error),
                    const SizedBox(height: 12),
                    Text('${snap.error}', textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _refresh,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Réessayer'),
                    ),
                  ],
                ),
              ),
            );
          }

          final data = snap.data!;
          final trips = data.trips;

          if (trips.isEmpty) {
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (!data.cloudOk) _offlineBanner(cs),
                  const SizedBox(height: 100),
                  Icon(Icons.route, size: 56, color: cs.outline),
                  const SizedBox(height: 16),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      'Aucun trajet pour le moment.\n'
                      'Roulez avec le capteur connecté à l\'application, ou appuyez '
                      'sur « Récupérer depuis la carte » sur l\'écran d\'accueil.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: trips.length + (data.cloudOk ? 0 : 1),
              separatorBuilder: (context, index) => const SizedBox(height: 8),
              itemBuilder: (context, i) {
                if (!data.cloudOk) {
                  if (i == 0) return _offlineBanner(cs);
                  i -= 1;
                }
                final t = trips[i];
                final s = t.start;
                final e = t.end;
                return Card(
                  elevation: 0,
                  color: cs.surfaceContainerLow,
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    leading: CircleAvatar(
                      backgroundColor: cs.primaryContainer,
                      child: Icon(Icons.route, color: cs.onPrimaryContainer),
                    ),
                    title: Text(
                      '${pad2(s.day)}/${pad2(s.month)}/${s.year}   '
                      '${pad2(s.hour)}:${pad2(s.minute)} → ${pad2(e.hour)}:${pad2(e.minute)}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      '${t.distanceKm.toStringAsFixed(2)} km  ·  '
                      '${formatDuration(t.duration)}  ·  '
                      'moy. ${t.avgSpeedKmh.toStringAsFixed(1)} km/h',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => TripMapScreen(trip: t)),
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
