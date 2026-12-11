import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/trip.dart';
import '../widgets/track_map.dart';

class TripMapScreen extends StatefulWidget {
  const TripMapScreen({super.key, required this.trip});

  final Trip trip;

  @override
  State<TripMapScreen> createState() => _TripMapScreenState();
}

class _TripMapScreenState extends State<TripMapScreen> {
  late final TrackPath _path = TrackPath.from(widget.trip.points);
  late int _idx = _path.length - 1; // le vélo est affiché à l'arrivée
  Timer? _timer;
  bool _playing = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    if (mounted) setState(() => _playing = false);
  }

  /// Rejeu : le vélo parcourt le trajet en une quinzaine de secondes.
  void _togglePlay() {
    if (_playing) {
      _stop();
      return;
    }
    if (_idx >= _path.length - 1) _idx = 0;
    final step = math.max(1, _path.length ~/ 200);
    _timer = Timer.periodic(const Duration(milliseconds: 70), (_) {
      if (_idx >= _path.length - 1) {
        _stop();
        return;
      }
      setState(() => _idx = math.min(_path.length - 1, _idx + step));
    });
    setState(() => _playing = true);
  }

  Widget _stat(IconData icon, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Column(
        children: [
          Icon(icon, color: cs.primary, size: 22),
          const SizedBox(height: 4),
          FittedBox(
            child: Text(
              value,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
          Text(
            label,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final trip = widget.trip;
    final s = trip.start;
    final n = _path.length;
    final t = _path.times[_idx].toLocal();

    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Trajet du ${pad2(s.day)}/${pad2(s.month)}/${s.year}',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: Stack(
        children: [
          TrackMap(
            path: _path,
            bikeIndex: _idx,
            padding: const EdgeInsets.fromLTRB(40, 70, 40, 260),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: SafeArea(
              child: Card(
                elevation: 4,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          _stat(
                            Icons.route,
                            'Distance',
                            '${trip.distanceKm.toStringAsFixed(2)} km',
                          ),
                          _stat(
                            Icons.timer,
                            'Durée',
                            formatDuration(trip.duration),
                          ),
                          _stat(
                            Icons.speed,
                            'Vitesse moy.',
                            '${trip.avgSpeedKmh.toStringAsFixed(1)} km/h',
                          ),
                          _stat(
                            Icons.bolt,
                            'Vitesse max',
                            '${trip.maxSpeedKmh.toStringAsFixed(1)} km/h',
                          ),
                        ],
                      ),
                      const Divider(height: 20),
                      Row(
                        children: [
                          IconButton.filled(
                            tooltip: _playing ? 'Pause' : 'Rejouer le trajet',
                            icon: Icon(
                              _playing ? Icons.pause : Icons.play_arrow,
                            ),
                            onPressed: n > 1 ? _togglePlay : null,
                          ),
                          Expanded(
                            child: Slider(
                              value: _idx.toDouble(),
                              min: 0,
                              max: math.max(1, n - 1).toDouble(),
                              onChanged: n > 1
                                  ? (v) {
                                      if (_playing) _stop();
                                      setState(() => _idx = v.round());
                                    }
                                  : null,
                            ),
                          ),
                        ],
                      ),
                      Text(
                        '${pad2(t.hour)}:${pad2(t.minute)}:${pad2(t.second)}  ·  '
                        '${_path.speeds[_idx].toStringAsFixed(1)} km/h',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
