import 'dart:async';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../models/tracker_message.dart';
import 'cloud_service.dart';
import 'local_db.dart';
import 'serial_link.dart';

enum LinkStatus { disconnected, connecting, connected }

class TrackerController extends ChangeNotifier {
  TrackerController(this._link, {CloudService? cloud, LocalDb? db})
    : _cloud = cloud ?? CloudService(),
      _db = db ?? LocalDb.instance {
    _linesSub = _link.lines.listen(_onLine);
    _dropSub = _link.disconnected.listen((_) {
      _status = LinkStatus.disconnected;
      _fix = null;
      _error = 'Connexion perdue';
      _failWaiters('Connexion perdue');
      notifyListeners();
    });
    unawaited(_initStorage());
  }

  static const _maxTrackPoints = 600;

  /// true : l'envoi vers Firebase se fait uniquement en Wi-Fi (jamais en données mobiles).
  static const bool wifiOnly = true;

  final SerialLink _link;
  final CloudService _cloud;
  final LocalDb _db;
  late final StreamSubscription<String> _linesSub;
  late final StreamSubscription<void> _dropSub;
  StreamSubscription<List<ConnectivityResult>>? _netSub;
  Timer? _uploadTimer;
  bool _disposed = false;

  LinkStatus _status = LinkStatus.disconnected;
  String? _error;
  String? _deviceName;
  GpsPoint? _last;
  bool? _fix; // null = pas encore de données, false = pas de fix, true = fix
  int? _pending; // points en mémoire sur la carte
  int _received = 0;
  bool _scanning = false;
  bool _awaitingClear = false;
  final List<String> _log = [];
  final List<GpsPoint> _track = [];

  // --- stockage local (SQLite) et envoi Firebase ---
  int _localPending = 0; // points du téléphone pas encore envoyés
  int _liveSinceCount = 0;
  bool _online = false; // Wi-Fi disponible ?
  bool _uploading = false;
  bool _uploadFailed = false;
  String? _uploadMessage;

  // --- récupération carte -> téléphone ---
  bool _syncing = false;
  bool _syncFailed = false;
  String? _syncMessage;
  int _stored = 0;
  List<GpsPoint>? _batch; // points H reçus pendant un lot
  Completer<int>? _batchEnd; // complété par la ligne E,n
  Completer<int>? _ackWait; // complété par la ligne K,n

  LinkStatus get status => _status;
  String? get error => _error;
  String? get deviceName => _deviceName;
  GpsPoint? get last => _last;
  bool? get fix => _fix;
  int? get pending => _pending;
  int get received => _received;
  bool get scanning => _scanning;
  bool get syncing => _syncing;
  bool get syncFailed => _syncFailed;
  String? get syncMessage => _syncMessage;
  int get localPending => _localPending;
  bool get online => _online;
  bool get uploading => _uploading;
  bool get uploadFailed => _uploadFailed;
  String? get uploadMessage => _uploadMessage;
  List<String> get log => List.unmodifiable(_log);
  List<GpsPoint> get track => List.unmodifiable(_track);

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // ------------------------------------------------------------------
  // Démarrage : base locale + surveillance du réseau
  // ------------------------------------------------------------------

  Future<void> _initStorage() async {
    try {
      await _db.purgeSynced();
      _localPending = await _db.countUnsynced();
    } catch (e) {
      debugPrint('SQLite : $e');
    }
    try {
      _setNetwork(await Connectivity().checkConnectivity());
      _netSub = Connectivity().onConnectivityChanged.listen(_setNetwork);
    } catch (e) {
      debugPrint('Connectivity : $e');
    }
    // Filet de sécurité : tente un envoi toutes les 60 s tant qu'il reste des points
    _uploadTimer = Timer.periodic(
      const Duration(seconds: 60),
      (_) => uploadPending(),
    );
    notifyListeners();
  }

  void _setNetwork(List<ConnectivityResult> r) {
    final wasOnline = _online;
    _online =
        r.contains(ConnectivityResult.wifi) ||
        r.contains(ConnectivityResult.ethernet) ||
        (!wifiOnly && r.contains(ConnectivityResult.mobile));
    notifyListeners();
    if (_online && !wasOnline) {
      unawaited(uploadPending()); // le Wi-Fi vient d'arriver
    }
  }

  Future<void> _refreshLocalCount() async {
    try {
      _localPending = await _db.countUnsynced();
    } catch (_) {}
  }

  // ------------------------------------------------------------------
  // SQLite -> Firebase (sans authentification)
  // ------------------------------------------------------------------

  /// Envoie vers Firebase les points enregistrés dans le téléphone.
  /// Appelée automatiquement quand le Wi-Fi arrive ; [force] l'autorise sans Wi-Fi
  /// (bouton « Envoyer maintenant »).
  Future<void> uploadPending({bool force = false}) async {
    if (_uploading) return;
    if (!force && !_online) return;

    try {
      if (!force && await _db.countUnsynced() == 0) return;
    } catch (_) {
      return;
    }

    _uploading = true;
    _uploadFailed = false;
    _uploadMessage = 'Envoi vers Firebase…';
    notifyListeners();

    var sent = 0;
    try {
      while (true) {
        final rows = await _db.unsynced(limit: 400);
        if (rows.isEmpty) break;
        await _cloud.uploadPoints(
          rows,
        ); // exception si le serveur n'a pas confirmé
        await _db.markSynced(rows);
        sent += rows.length;
        await _refreshLocalCount();
        notifyListeners();
      }
      _uploadMessage = sent > 0
          ? '$sent points envoyés vers Firebase'
          : 'Rien à envoyer : tout est déjà sur Firebase';
    } catch (e) {
      _uploadFailed = true;
      _uploadMessage =
          'Envoi impossible : ${_friendly(e)} (les points restent dans le téléphone)';
    } finally {
      _uploading = false;
      await _refreshLocalCount();
      notifyListeners();
    }
  }

  // ------------------------------------------------------------------
  // Liaison BLE
  // ------------------------------------------------------------------

  /// Supprime TOUS les points enregistrés dans le téléphone (SQLite), envoyés ou non.
  /// La mémoire de la carte STM32 n'est pas touchée (c'est le rôle du bouton Reset).
  Future<void> clearLocal() async {
    try {
      await _db.clearAll();
      _localPending = 0;
      _uploadFailed = false;
      _uploadMessage = 'Base du téléphone vidée';
    } catch (e) {
      _uploadFailed = true;
      _uploadMessage = 'Impossible de vider la base : $e';
    }
    notifyListeners();
  }

  /// Prépare le Bluetooth puis scanne les cartes BikeTracker à proximité.
  Future<List<PairedDevice>> loadDevices() async {
    _error = null;
    _scanning = true;
    notifyListeners();
    try {
      if (!await _link.ensureReady()) {
        throw Exception(
          'Autorisation Bluetooth refusée ou Bluetooth désactivé',
        );
      }
      return await _link.pairedDevices();
    } finally {
      _scanning = false;
      notifyListeners();
    }
  }

  Future<void> connect(PairedDevice device) async {
    _status = LinkStatus.connecting;
    _error = null;
    _deviceName = device.name;
    _last = null;
    _fix = null;
    _pending = null;
    _received = 0;
    _syncMessage = null;
    _track.clear();
    notifyListeners();
    try {
      await _link.connect(device.address);
      _status = LinkStatus.connected;
    } catch (e) {
      _status = LinkStatus.disconnected;
      _error = 'Connexion impossible : ${_friendly(e)}';
    }
    notifyListeners();
  }

  Future<void> disconnect() async {
    await _link.disconnect();
    _status = LinkStatus.disconnected;
    _fix = null;
    notifyListeners();
  }

  Future<void> requestCount() => _send('COUNT');

  /// Vide la mémoire flash QSPI de la carte (la carte répond K,0 après ~5 s).
  Future<void> requestClear() {
    _awaitingClear = true;
    return _send('CLEAR');
  }

  Future<void> _send(String command) async {
    try {
      await _link.send(command);
    } catch (e) {
      _error = 'Envoi impossible : $e';
      notifyListeners();
    }
  }

  // ------------------------------------------------------------------
  // Carte -> SQLite : H (lot de 10 points) -> SQLite -> ACK -> répéter
  // La carte ne supprime ses points QUE si SQLite les a bien enregistrés.
  // ------------------------------------------------------------------

  Future<void> syncFromBoard() async {
    if (_syncing || _status != LinkStatus.connected) return;
    _syncing = true;
    _syncFailed = false;
    _stored = 0;
    _syncMessage = 'Lecture de la mémoire de la carte…';
    notifyListeners();

    try {
      while (true) {
        final batch = await _fetchBatch();
        if (batch.isEmpty) break; // plus rien sur la carte

        await _db.insertGpsPoints(batch); // enregistré dans le téléphone

        final deleted = await _ack(); // seulement maintenant, la carte supprime
        if (deleted == 0) {
          throw Exception(
            'La carte n\'a supprimé aucun point (arrêt de sécurité)',
          );
        }
        _stored += batch.length;
        _syncMessage = 'Enregistrement dans le téléphone… ($_stored points)';
        if (_pending != null) _pending = math.max(0, _pending! - deleted);
        await _refreshLocalCount();
        notifyListeners();
      }

      _syncMessage = _stored == 0
          ? 'Rien à récupérer : la mémoire de la carte est vide'
          : 'Terminé : $_stored points enregistrés dans le téléphone et supprimés de la carte';
      await requestCount();
      unawaited(uploadPending()); // envoi vers Firebase si le Wi-Fi est là
    } catch (e) {
      _syncFailed = true;
      _syncMessage = 'Échec : ${_friendly(e)}';
    } finally {
      _syncing = false;
      await _refreshLocalCount();
      notifyListeners();
    }
  }

  Future<List<GpsPoint>> _fetchBatch() async {
    final collected = <GpsPoint>[];
    final end = Completer<int>();
    _batch = collected;
    _batchEnd = end;
    try {
      await _link.send('H');
      final expected = await end.future.timeout(const Duration(seconds: 20));
      if (collected.length != expected) {
        throw Exception(
          'Lot incomplet (${collected.length}/$expected) : rien n\'a été supprimé sur la carte',
        );
      }
      return collected;
    } finally {
      _batch = null;
      _batchEnd = null;
    }
  }

  Future<int> _ack() async {
    final w = Completer<int>();
    _ackWait = w;
    try {
      await _link.send('ACK');
      return await w.future.timeout(const Duration(seconds: 10));
    } finally {
      _ackWait = null;
    }
  }

  void _failWaiters(String message) {
    final b = _batchEnd;
    if (b != null && !b.isCompleted) b.completeError(Exception(message));
    final a = _ackWait;
    if (a != null && !a.isCompleted) a.completeError(Exception(message));
  }

  String _friendly(Object e) {
    if (e is TimeoutException) {
      return 'délai dépassé (carte ou connexion internet)';
    }
    final s = e.toString();
    if (s.contains('permission-denied') || s.contains('Permission denied')) {
      return 'accès refusé par Firebase (vérifiez les règles .read / .write dans Realtime Database)';
    }
    return s.replaceFirst('Exception: ', '');
  }

  // ------------------------------------------------------------------
  // Points reçus en direct : enregistrés dans SQLite au fil de l'eau
  // ------------------------------------------------------------------

  void _storeLive(GpsPoint p) {
    if (p.satellites != null && p.satellites! < 4) {
      return; // position trop peu fiable
    }
    _db
        .insertGpsPoints([p])
        .then((_) {
          if (++_liveSinceCount >= 10) {
            _liveSinceCount = 0;
            _refreshLocalCount().then((_) => notifyListeners());
          }
        })
        .catchError((Object e) => debugPrint('SQLite : $e'));
  }

  void _onLine(String line) {
    _log.add(line);
    if (_log.length > 30) _log.removeAt(0);

    switch (TrackerParser.parse(line)) {
      case GpsPoint p when p.fromHistory:
        _batch?.add(p);
      case GpsPoint p:
        _last = p;
        _fix = true;
        _received++;
        _track.add(p);
        if (_track.length > _maxTrackPoints) _track.removeAt(0);
        _storeLive(p);
      case NoFix():
        _fix = false;
      case CountReply c:
        _pending = c.count;
        _awaitingClear = false;
      case BatchEnd e:
        final w = _batchEnd;
        if (w != null && !w.isCompleted) w.complete(e.count);
      case AckReply a:
        final w = _ackWait;
        if (w != null && !w.isCompleted) {
          w.complete(a.deleted);
        } else if (_awaitingClear) {
          _pending = 0;
          _awaitingClear = false;
        } else if (_pending != null) {
          _pending = math.max(0, _pending! - a.deleted);
        }
      case _:
        break;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _linesSub.cancel();
    _dropSub.cancel();
    _netSub?.cancel();
    _uploadTimer?.cancel();
    _link.disconnect();
    super.dispose();
  }
}
