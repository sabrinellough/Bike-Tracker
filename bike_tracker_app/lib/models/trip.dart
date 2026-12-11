import 'tracker_message.dart';

String pad2(int n) => n.toString().padLeft(2, '0');

String formatDuration(Duration d) {
  if (d.inMinutes < 1) return '${d.inSeconds} s';
  final h = d.inHours;
  final m = d.inMinutes % 60;
  return h > 0 ? '$h h ${pad2(m)} min' : '$m min';
}

class TrackPoint {
  final DateTime t; // UTC
  final double lat;
  final double lon;
  final double speedKmh;
  final double distKm; // distance cumulée comptée par la carte

  const TrackPoint({
    required this.t,
    required this.lat,
    required this.lon,
    required this.speedKmh,
    required this.distKm,
  });

  /// Point reçu en direct de la carte -> point utilisable par la carte et l'historique.
  factory TrackPoint.fromGps(GpsPoint g) => TrackPoint(
    t: g.utc,
    lat: g.lat,
    lon: g.lon,
    speedKmh: g.speedKmh,
    distKm: g.distanceKm,
  );
}

/// Un trajet = suite de points en mouvement, sans pause de plus de [maxGap].
class Trip {
  /// En dessous de cette vitesse, le vélo est considéré à l'arrêt
  /// (même seuil que dans le firmware).
  static const minMoveKmh = 1.5;
  static const maxGap = Duration(minutes: 5);

  final List<TrackPoint> points;
  const Trip(this.points);

  DateTime get start => points.first.t.toLocal();
  DateTime get end => points.last.t.toLocal();
  Duration get duration => points.last.t.difference(points.first.t);

  /// Somme des écarts du compteur de la carte (un redémarrage de la carte remet
  /// le compteur à zéro : l'écart négatif est simplement ignoré).
  double get distanceKm {
    var s = 0.0;
    for (var i = 1; i < points.length; i++) {
      final d = points[i].distKm - points[i - 1].distKm;
      if (d > 0) s += d;
    }
    return s;
  }

  double get avgSpeedKmh =>
      points.fold<double>(0, (a, p) => a + p.speedKmh) / points.length;

  double get maxSpeedKmh =>
      points.map((p) => p.speedKmh).reduce((a, b) => a > b ? a : b);

  /// Découpe la liste de points en trajets, du plus récent au plus ancien.
  static List<Trip> group(List<TrackPoint> all) {
    final moving = all.where((p) => p.speedKmh >= minMoveKmh).toList()
      ..sort((a, b) => a.t.compareTo(b.t));

    final trips = <Trip>[];
    var cur = <TrackPoint>[];
    for (final p in moving) {
      if (cur.isNotEmpty && p.t.difference(cur.last.t) > maxGap) {
        if (cur.length >= 2) trips.add(Trip(cur));
        cur = [];
      }
      cur.add(p);
    }
    if (cur.length >= 2) trips.add(Trip(cur));
    return trips.reversed.toList();
  }
}
