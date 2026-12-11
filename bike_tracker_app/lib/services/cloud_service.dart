import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';

import '../models/trip.dart';

class CloudService {
  static const trackerId = 'bike-1';
  static const _dbUrl =
      'https://bike-tracker-647a3-default-rtdb.europe-west1.firebasedatabase.app';

  DatabaseReference get _points => FirebaseDatabase.instanceFor(
    app: Firebase.app(),
    databaseURL: _dbUrl,
  ).ref('trackers/$trackerId/points');

  static double _f(double v) => v.isFinite ? v : 0.0;

  Future<void> uploadPoints(List<TrackPoint> pts) async {
    if (pts.isEmpty) return;
    final updates = <String, Object?>{};
    for (final p in pts) {
      final id = (p.t.millisecondsSinceEpoch ~/ 1000).toString();
      updates[id] = {
        't': p.t.millisecondsSinceEpoch ~/ 1000,
        'lat': _f(p.lat),
        'lon': _f(p.lon),
        'speed': _f(p.speedKmh),
        'dist': _f(p.distKm),
      };
    }
    await _points.update(updates).timeout(const Duration(seconds: 30));
  }

  Future<List<TrackPoint>> loadPoints({
    int days = 14,
    int limit = 20000,
  }) async {
    final since = DateTime.now()
        .toUtc()
        .subtract(Duration(days: days))
        .millisecondsSinceEpoch;
    final snap = await _points
        .orderByChild('t')
        .startAt(since)
        .limitToFirst(limit)
        .get()
        .timeout(const Duration(seconds: 12));

    final out = <TrackPoint>[];
    for (final c in snap.children) {
      final m = c.value;
      if (m is! Map) continue;
      out.add(
        TrackPoint(
          t: DateTime.fromMillisecondsSinceEpoch(
            (m['t'] as num).toInt(),
            isUtc: true,
          ),
          lat: (m['lat'] as num).toDouble(),
          lon: (m['lon'] as num).toDouble(),
          speedKmh: (m['speed'] as num).toDouble(),
          distKm: (m['dist'] as num).toDouble(),
        ),
      );
    }
    return out;
  }
}
