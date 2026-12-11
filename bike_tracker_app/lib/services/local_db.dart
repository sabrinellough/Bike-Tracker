import 'package:sqflite/sqflite.dart';

import '../models/tracker_message.dart';
import '../models/trip.dart';

/// Base SQLite du téléphone : tout ce que l'application reçoit de la carte y est
/// enregistré d'abord. Un point est envoyé vers Firebase plus tard (Wi-Fi), puis
/// marqué `synced = 1`.
///
/// Clé primaire = heure du point en secondes (UTC) : recevoir deux fois le même
/// point (en direct puis dans l'historique de la carte) ne crée pas de doublon.
class LocalDb {
  LocalDb._();
  static final LocalDb instance = LocalDb._();

  Database? _db;

  Future<Database> get _database async {
    final existing = _db;
    if (existing != null) return existing;
    final path = '${await getDatabasesPath()}/biketracker.db';
    final db = await openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE points(
            ts     INTEGER PRIMARY KEY,
            lat    REAL    NOT NULL,
            lon    REAL    NOT NULL,
            speed  REAL    NOT NULL,
            dist   REAL    NOT NULL,
            synced INTEGER NOT NULL DEFAULT 0
          )''');
        await db.execute('CREATE INDEX idx_points_synced ON points(synced)');
      },
    );
    _db = db;
    return db;
  }

  static int _ts(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;

  TrackPoint _fromRow(Map<String, Object?> r) => TrackPoint(
    t: DateTime.fromMillisecondsSinceEpoch(
      (r['ts'] as int) * 1000,
      isUtc: true,
    ),
    lat: (r['lat'] as num).toDouble(),
    lon: (r['lon'] as num).toDouble(),
    speedKmh: (r['speed'] as num).toDouble(),
    distKm: (r['dist'] as num).toDouble(),
  );

  /// Enregistre des points (les doublons sont ignorés).
  Future<void> insertGpsPoints(List<GpsPoint> pts) async {
    if (pts.isEmpty) return;
    final db = await _database;
    final batch = db.batch();
    for (final g in pts) {
      batch.insert('points', {
        'ts': _ts(g.utc),
        'lat': g.lat,
        'lon': g.lon,
        'speed': g.speedKmh,
        'dist': g.distanceKm,
        'synced': 0,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await batch.commit(noResult: true);
  }

  /// Points pas encore envoyés vers Firebase, du plus ancien au plus récent.
  Future<List<TrackPoint>> unsynced({int limit = 400}) async {
    final db = await _database;
    final rows = await db.query(
      'points',
      where: 'synced = 0',
      orderBy: 'ts',
      limit: limit,
    );
    return rows.map(_fromRow).toList();
  }

  Future<void> markSynced(List<TrackPoint> pts) async {
    if (pts.isEmpty) return;
    final db = await _database;
    final batch = db.batch();
    for (final p in pts) {
      batch.update(
        'points',
        {'synced': 1},
        where: 'ts = ?',
        whereArgs: [_ts(p.t)],
      );
    }
    await batch.commit(noResult: true);
  }

  Future<int> countUnsynced() async {
    final db = await _database;
    return Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM points WHERE synced = 0'),
        ) ??
        0;
  }

  Future<int> countAll() async {
    final db = await _database;
    return Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM points'),
        ) ??
        0;
  }

  /// Tous les points des [days] derniers jours (pour l'historique).
  Future<List<TrackPoint>> allPoints({int days = 14}) async {
    final db = await _database;
    final since = DateTime.now().toUtc().subtract(Duration(days: days));
    final rows = await db.query(
      'points',
      where: 'ts > ?',
      whereArgs: [_ts(since)],
      orderBy: 'ts',
    );
    return rows.map(_fromRow).toList();
  }

  /// Supprime TOUS les points enregistrés dans le téléphone (envoyés ou non).
  Future<void> clearAll() async {
    final db = await _database;
    await db.delete('points');
  }

  /// Supprime les vieux points déjà envoyés (la base ne grossit pas indéfiniment).
  Future<void> purgeSynced({int olderThanDays = 60}) async {
    final db = await _database;
    final limit = DateTime.now().toUtc().subtract(
      Duration(days: olderThanDays),
    );
    await db.delete(
      'points',
      where: 'synced = 1 AND ts < ?',
      whereArgs: [_ts(limit)],
    );
  }
}
