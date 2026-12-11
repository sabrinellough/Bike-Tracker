sealed class TrackerMessage {
  const TrackerMessage();
}

class GpsPoint extends TrackerMessage {
  final DateTime utc;
  final double lat;
  final double lon;
  final double speedKmh;
  final double distanceKm;
  final bool fromHistory;
  final int? satellites; // présent dans les trames D, absent des trames H

  const GpsPoint({
    required this.utc,
    required this.lat,
    required this.lon,
    required this.speedKmh,
    required this.distanceKm,
    required this.fromHistory,
    this.satellites,
  });

  /// Heure locale du téléphone (la Tunisie est en UTC+1)
  DateTime get local => utc.toLocal();
}

class NoFix extends TrackerMessage {
  const NoFix();
}

class CountReply extends TrackerMessage {
  final int count;
  const CountReply(this.count);
}

class AckReply extends TrackerMessage {
  final int deleted;
  const AckReply(this.deleted);
}

class BatchEnd extends TrackerMessage {
  final int count;
  const BatchEnd(this.count);
}

class TrackerParser {
  /// Retourne null si la ligne est vide, inconnue ou corrompue.
  static TrackerMessage? parse(String raw) {
    final line = raw.trim();
    if (line.isEmpty) return null;

    final f = line.split(',');
    final type = f[0];

    if (type == 'D' || type == 'H') return _point(f, fromHistory: type == 'H');
    if (type == 'N') return const NoFix();

    final n = f.length == 2 ? int.tryParse(f[1]) : null;
    if (n == null) return null;
    if (type == 'C') return CountReply(n);
    if (type == 'K') return AckReply(n);
    if (type == 'E') return BatchEnd(n);
    return null;
  }

  // D,ddmmyy,hhmmss,lat,lon,vitesse,distance,satellites   (8 champs)
  // H,ddmmyy,hhmmss,lat,lon,vitesse,distance              (7 champs)
  static GpsPoint? _point(List<String> f, {required bool fromHistory}) {
    if (f.length != 7 && f.length != 8) return null;

    final utc = _utc(f[1], f[2]);
    final lat = double.tryParse(f[3]);
    final lon = double.tryParse(f[4]);
    final speed = double.tryParse(f[5]);
    final dist = double.tryParse(f[6]);
    final sats = f.length == 8 ? int.tryParse(f[7]) : null;

    if (utc == null ||
        lat == null ||
        lon == null ||
        speed == null ||
        dist == null) {
      return null;
    }
    if (lat.abs() > 90 || lon.abs() > 180) return null;

    return GpsPoint(
      utc: utc,
      lat: lat,
      lon: lon,
      speedKmh: speed,
      distanceKm: dist,
      fromHistory: fromHistory,
      satellites: sats,
    );
  }

  static DateTime? _utc(String d, String t) {
    if (d.length != 6 || t.length != 6) return null;

    final day = int.tryParse(d.substring(0, 2));
    final month = int.tryParse(d.substring(2, 4));
    final year = int.tryParse(d.substring(4, 6));
    final hour = int.tryParse(t.substring(0, 2));
    final minute = int.tryParse(t.substring(2, 4));
    final second = int.tryParse(t.substring(4, 6));

    if (day == null ||
        month == null ||
        year == null ||
        hour == null ||
        minute == null ||
        second == null) {
      return null;
    }
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    if (hour > 23 || minute > 59 || second > 59) return null;

    return DateTime.utc(2000 + year, month, day, hour, minute, second);
  }
}
