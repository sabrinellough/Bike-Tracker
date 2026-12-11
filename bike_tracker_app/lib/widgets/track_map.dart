import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/trip.dart';

/// Trajet prêt à dessiner : points nettoyés et lissés.
///
/// - un point à moins de 2,5 m du précédent est ignoré (le GPS « tremble » à l'arrêt),
/// - deux passes de moyenne glissante lissent les zigzags,
/// - le premier et le dernier point restent exacts (le vélo est bien sur sa vraie position).
class TrackPath {
  TrackPath._(this.points, this.speeds, this.times);

  final List<LatLng> points;
  final List<double> speeds; // km/h, un par point
  final List<DateTime> times; // UTC, un par point

  bool get isEmpty => points.isEmpty;
  int get length => points.length;
  LatLng get last => points.last;

  static const _minStepMeters = 2.5;

  /// ~54 km/h : au-delà, le « saut » entre deux points vient d'une erreur GPS.
  static const _maxMetersPerSecond = 15.0;

  factory TrackPath.from(List<TrackPoint> raw) {
    const dist = Distance();
    final pts = <LatLng>[];
    final sp = <double>[];
    final tm = <DateTime>[];
    var skipped = 0;

    // 1) on écarte les points trop proches (tremblement à l'arrêt)
    //    et les sauts impossibles (position GPS aberrante, surtout au démarrage)
    for (var i = 0; i < raw.length; i++) {
      final p = raw[i];
      final ll = LatLng(p.lat, p.lon);
      final isLast = i == raw.length - 1;

      if (pts.isNotEmpty) {
        final d = dist(pts.last, ll);
        if (!isLast && d < _minStepMeters) continue;
        final dt = p.t.difference(tm.last).inSeconds;
        if (dt > 0 && d / dt > _maxMetersPerSecond && skipped < 3) {
          skipped++;
          continue;
        }
      }
      skipped = 0;
      pts.add(ll);
      sp.add(p.speedKmh);
      tm.add(p.t);
    }

    // 2) filtre médian sur 5 points : supprime les pics isolés
    //    (le dernier point reste brut : le vélo est affiché sur sa vraie position)
    double median(List<double> v) {
      v.sort();
      return v[v.length ~/ 2];
    }

    final med = List<LatLng>.of(pts);
    for (var i = 0; i < pts.length - 1; i++) {
      final lo = math.max(0, i - 2);
      final hi = math.min(pts.length - 1, i + 2);
      final lats = <double>[];
      final lons = <double>[];
      for (var k = lo; k <= hi; k++) {
        lats.add(pts[k].latitude);
        lons.add(pts[k].longitude);
      }
      med[i] = LatLng(median(lats), median(lons));
    }

    // 3) deux passes de moyenne pondérée : tracé plus fluide
    final smooth = List<LatLng>.of(med);
    for (var pass = 0; pass < 2; pass++) {
      final prev = List<LatLng>.of(smooth);
      for (var i = 1; i < prev.length - 1; i++) {
        smooth[i] = LatLng(
          (prev[i - 1].latitude + 2 * prev[i].latitude + prev[i + 1].latitude) /
              4,
          (prev[i - 1].longitude +
                  2 * prev[i].longitude +
                  prev[i + 1].longitude) /
              4,
        );
      }
    }
    return TrackPath._(smooth, sp, tm);
  }
}

/// Couleur d'un tronçon selon la vitesse : vert (lent) -> jaune -> rouge (rapide).
Color speedColor(double kmh, double maxKmh) {
  final t = (kmh / maxKmh).clamp(0.0, 1.0);
  final level =
      (t * 7).round() / 7; // 8 paliers : permet de regrouper les tronçons
  return HSVColor.fromAHSV(1, 140 * (1 - level), 0.85, 0.85).toColor();
}

/// Carte OpenStreetMap avec le trajet et le marqueur vélo.
class TrackMap extends StatefulWidget {
  const TrackMap({
    super.key,
    required this.path,
    this.live = false,
    this.interactive = true,
    this.showControls = true,
    this.showLegend = true,
    this.bikeIndex,
    this.maxSpeedKmh = 30,
    this.padding = const EdgeInsets.all(48),
    this.emptyText = 'Le tracé apparaît dès qu\'une position GPS est reçue.',
  });

  final TrackPath path;

  /// true : la carte suit le vélo en direct.
  final bool live;

  /// false : carte figée (aperçu dans l'écran d'accueil).
  final bool interactive;
  final bool showControls;
  final bool showLegend;

  /// Position du vélo sur le tracé (par défaut : le dernier point).
  final int? bikeIndex;
  final double maxSpeedKmh;
  final EdgeInsets padding;
  final String emptyText;

  @override
  State<TrackMap> createState() => _TrackMapState();
}

class _TrackMapState extends State<TrackMap> {
  final _mc = MapController();
  bool _ready = false;
  bool _follow = true;
  bool _centered = false;

  LatLngBounds? get _bounds => widget.path.length >= 2
      ? LatLngBounds.fromPoints(widget.path.points)
      : null;

  bool _degenerate(LatLngBounds b) =>
      (b.north - b.south).abs() < 1e-5 && (b.east - b.west).abs() < 1e-5;

  MapOptions _options() {
    final p = widget.path;
    final inter = InteractionOptions(
      flags: widget.interactive
          ? InteractiveFlag.all & ~InteractiveFlag.rotate
          : InteractiveFlag.none,
    );

    void ready() => _ready = true;
    void moved(MapCamera camera, bool hasGesture) {
      if (hasGesture && _follow && widget.live && mounted) {
        setState(() => _follow = false); // l'utilisateur a déplacé la carte
      }
    }

    if (p.isEmpty) {
      return MapOptions(
        initialCenter: const LatLng(36.8065, 10.1815),
        initialZoom: 11,
        interactionOptions: inter,
        backgroundColor: const Color(0xFFE5E3DF),
        onMapReady: ready,
        onPositionChanged: moved,
      );
    }
    final b = _bounds;
    if (!widget.live && b != null && !_degenerate(b)) {
      _centered = true;
      return MapOptions(
        initialCameraFit: CameraFit.bounds(bounds: b, padding: widget.padding),
        interactionOptions: inter,
        backgroundColor: const Color(0xFFE5E3DF),
        onMapReady: ready,
        onPositionChanged: moved,
      );
    }
    _centered = true;
    return MapOptions(
      initialCenter: p.last,
      initialZoom: 17,
      interactionOptions: inter,
      backgroundColor: const Color(0xFFE5E3DF),
      onMapReady: ready,
      onPositionChanged: moved,
    );
  }

  late final MapOptions _mapOptions = _options();

  @override
  void didUpdateWidget(TrackMap old) {
    super.didUpdateWidget(old);
    if (!widget.live || !_ready || widget.path.isEmpty) return;

    final target = widget.path.last;
    if (!_centered) {
      _centered = true; // première position reçue : on zoome dessus
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _mc.move(target, 17);
      });
    } else if (_follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _mc.move(target, _mc.camera.zoom);
      });
    }
  }

  void _fitAll() {
    final b = _bounds;
    if (b == null || _degenerate(b)) return;
    if (widget.live) setState(() => _follow = false);
    _mc.fitCamera(CameraFit.bounds(bounds: b, padding: widget.padding));
  }

  void _recenter() {
    if (widget.path.isEmpty) return;
    setState(() => _follow = true);
    _mc.move(widget.path.last, 17);
  }

  /// Le tracé, d'abord un liseré blanc, puis des tronçons colorés selon la vitesse.
  List<Polyline> _polylines() {
    final path = widget.path;
    if (path.length < 2) return const [];

    Polyline poly(List<LatLng> pts, Color color, double width) => Polyline(
      points: pts,
      strokeWidth: width,
      color: color,
      strokeCap: StrokeCap.round,
      strokeJoin: StrokeJoin.round,
    );

    int bucket(int i) {
      final v = (path.speeds[i] + path.speeds[i + 1]) / 2;
      return ((v / widget.maxSpeedKmh).clamp(0.0, 1.0) * 7).round();
    }

    final out = <Polyline>[
      poly(path.points, Colors.white.withValues(alpha: 0.95), 10),
    ];

    // On regroupe les tronçons voisins de même couleur (peu d'objets à dessiner)
    var start = 0;
    var b = bucket(0);
    for (var i = 1; i < path.length - 1; i++) {
      final bi = bucket(i);
      if (bi != b) {
        out.add(
          poly(
            path.points.sublist(start, i + 1),
            speedColor(b / 7 * widget.maxSpeedKmh, widget.maxSpeedKmh),
            6,
          ),
        );
        start = i;
        b = bi;
      }
    }
    out.add(
      poly(
        path.points.sublist(start),
        speedColor(b / 7 * widget.maxSpeedKmh, widget.maxSpeedKmh),
        6,
      ),
    );
    return out;
  }

  Widget _controlButton(
    IconData icon,
    String tooltip,
    VoidCallback onTap, {
    bool active = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      elevation: 3,
      shape: const CircleBorder(),
      color: active ? cs.primary : cs.surface,
      child: IconButton(
        tooltip: tooltip,
        icon: Icon(icon, color: active ? cs.onPrimary : cs.onSurface),
        onPressed: onTap,
      ),
    );
  }

  Widget _legend() {
    final cs = Theme.of(context).colorScheme;
    final colors = [
      for (var i = 0; i <= 7; i++)
        speedColor(i / 7 * widget.maxSpeedKmh, widget.maxSpeedKmh),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('0', style: TextStyle(fontSize: 11)),
          const SizedBox(width: 6),
          Container(
            width: 70,
            height: 8,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              gradient: LinearGradient(colors: colors),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '${widget.maxSpeedKmh.round()}+ km/h',
            style: const TextStyle(fontSize: 11),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final path = widget.path;

    final markers = <Marker>[];
    if (!path.isEmpty) {
      markers.add(
        Marker(
          point: path.points.first,
          width: 30,
          height: 30,
          child: const _DotMarker(
            color: Color(0xFF2E7D32),
            icon: Icons.play_arrow,
          ),
        ),
      );
      if (!widget.live && path.length > 1) {
        markers.add(
          Marker(
            point: path.last,
            width: 30,
            height: 30,
            child: const _DotMarker(color: Color(0xFFC62828), icon: Icons.flag),
          ),
        );
      }
      final idx = (widget.bikeIndex ?? path.length - 1)
          .clamp(0, path.length - 1)
          .toInt();
      markers.add(
        Marker(
          point: path.points[idx],
          width: 56,
          height: 56,
          child: const _BikeMarker(),
        ),
      );
    }

    return Stack(
      children: [
        FlutterMap(
          mapController: _mc,
          options: _mapOptions,
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.example.bike_tracker',
            ),
            PolylineLayer(polylines: _polylines()),
            MarkerLayer(markers: markers),
            const RichAttributionWidget(
              attributions: [
                TextSourceAttribution('© contributeurs OpenStreetMap'),
              ],
            ),
          ],
        ),
        if (path.isEmpty)
          Center(
            child: Container(
              margin: const EdgeInsets.all(24),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: cs.surface.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Text(widget.emptyText, textAlign: TextAlign.center),
            ),
          ),
        if (widget.showControls && !path.isEmpty)
          Positioned(
            right: 10,
            top: 10,
            child: Column(
              children: [
                _controlButton(
                  Icons.zoom_out_map,
                  'Voir tout le trajet',
                  _fitAll,
                ),
                if (widget.live) ...[
                  const SizedBox(height: 8),
                  _controlButton(
                    _follow ? Icons.my_location : Icons.location_searching,
                    'Suivre le vélo',
                    _recenter,
                    active: _follow,
                  ),
                ],
              ],
            ),
          ),
        if (widget.showLegend && path.length >= 2)
          Positioned(left: 10, top: 10, child: _legend()),
      ],
    );
  }
}

/// Marqueur du vélo : pastille colorée avec halo.
class _BikeMarker extends StatelessWidget {
  const _BikeMarker();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: cs.primary.withValues(alpha: 0.22),
          ),
        ),
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: cs.primary,
            border: Border.all(color: Colors.white, width: 3),
            boxShadow: const [
              BoxShadow(
                color: Colors.black38,
                blurRadius: 6,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: const Icon(Icons.pedal_bike, color: Colors.white, size: 21),
        ),
      ],
    );
  }
}

/// Marqueur de départ / d'arrivée.
class _DotMarker extends StatelessWidget {
  const _DotMarker({required this.color, required this.icon});

  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(color: Colors.white, width: 2.5),
        boxShadow: const [
          BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 1)),
        ],
      ),
      child: Icon(icon, color: Colors.white, size: 16),
    );
  }
}
