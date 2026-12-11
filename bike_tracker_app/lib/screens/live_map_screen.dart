import 'package:flutter/material.dart';

import '../models/trip.dart';
import '../services/tracker_controller.dart';
import '../widgets/track_map.dart';

/// Carte plein écran qui suit le vélo en direct.
class LiveMapScreen extends StatelessWidget {
  const LiveMapScreen({super.key, required this.controller});

  final TrackerController controller;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final path = TrackPath.from([
          for (final g in controller.track) TrackPoint.fromGps(g),
        ]);
        final p = controller.last;
        final hasFix = controller.fix == true && p != null;

        return Scaffold(
          appBar: AppBar(
            title: const Text(
              'Trajet en direct',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          body: Stack(
            children: [
              TrackMap(
                path: path,
                live: true,
                padding: const EdgeInsets.fromLTRB(40, 70, 40, 140),
              ),
              if (hasFix)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 12,
                  child: SafeArea(
                    child: Card(
                      elevation: 4,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 14,
                          horizontal: 16,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            _info(
                              context,
                              p.speedKmh.toStringAsFixed(1),
                              'km/h',
                              big: true,
                            ),
                            _info(
                              context,
                              p.distanceKm.toStringAsFixed(3),
                              'km',
                            ),
                            _info(
                              context,
                              '${p.satellites ?? '—'}',
                              'satellites',
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (!hasFix)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 12,
                  child: SafeArea(
                    child: Card(
                      color: cs.secondaryContainer,
                      child: const Padding(
                        padding: EdgeInsets.all(14),
                        child: Text(
                          'En attente d\'un fix GPS… Placez le capteur à l\'extérieur.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _info(
    BuildContext context,
    String value,
    String unit, {
    bool big = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: big ? 30 : 20,
            fontWeight: FontWeight.bold,
            color: cs.primary,
          ),
        ),
        Text(unit, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
      ],
    );
  }
}
