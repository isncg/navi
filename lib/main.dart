import 'dart:async';
import 'dart:developer' as dev;
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_device_compass/flutter_device_compass.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:geolocator/geolocator.dart';

import 'common.dart';
import 'coord.dart';
import 'painters.dart';
import 'tiles.dart';
import 'track_io.dart';
import 'ui.dart';

void main() {
  FlutterError.onError = (details) {
    dev.log('FlutterError: ${details.exceptionAsString()}', name: 'Navi');
  };
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Navi',
      debugShowCheckedModeBanner: false,
      theme: buildNaviTheme(),
      home: const MapPage(),
    );
  }
}

class MapPage extends StatefulWidget {
  const MapPage({super.key});

  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> {
  LatLng _center = const LatLng(39.9042, 116.4074);
  bool _located = false;
  bool _failed = false;
  double? _accuracy;
  final _mapController = MapController();
  double _heading = -1;
  StreamSubscription<CompassEvent>? _compassSub;

  bool _recording = false;
  final _track = <TrackPoint>[];
  int _elapsedSeconds = 0;
  int _currentSegment = 0;
  Timer? _timer;
  Timer? _autoSaveTimer;
  Timer? _safetyTimer;
  late final TrackStorage _trackStorage;
  DateTime? _lastBackPress;
  bool _showExitTip = false;
  Timer? _exitTipTimer;
  StreamSubscription<Position>? _posSub;
  StreamSubscription<Position>? _locSub;

  bool _waypointMode = false;
  final _waypoints = <Waypoint>[];
  final _savedWaypoints = <List<Waypoint>>[];
  int _cameraVersion = 0;
  int _editingWaypointIndex = -1;
  int _editingSavedSetIndex = -1;
  int _editingSavedIndex = -1;
  final _editController = TextEditingController();

  List<TrackPoint>? _loadedTrack;
  String? _loadedTrackName;

  final _distanceCalc = const Distance();

  final _logs = <String>[];
  bool _showLogs = false;
  bool _cartographicMode = false;
  LatLng? _gridOrigin;
  bool _showCoordinates = false;

  bool _measureMode = false;
  bool _eraserMode = false;
  final _measurements = <Measurement>[];
  bool _measuring = false;
  LatLng? _measureStart;

  bool _downloading = false;
  int _downloadProgress = 0;
  int _downloadTotal = 0;
  bool _downloadCancel = false;
  Directory? _cacheDir;
  int _tileSourceIndex = 0;

  bool get _usingGcj02 => tileSources[_tileSourceIndex].$4;
  LatLng _forMap(LatLng p) => _usingGcj02 ? wgs84ToGcj02(p) : p;

  bool _debugSim = false;
  Timer? _simTimer;
  LatLng? _simPos;

  void _log(String msg, {Object? error}) {
    final ts = DateTime.now().toIso8601String().substring(11, 23);
    final text = '[$ts] $msg${error != null ? ' $error' : ''}';
    dev.log(msg, name: 'Navi', error: error);
    if (!mounted) return;
    setState(() {
      _logs.add(text);
      while (_logs.length > 200) {
        _logs.removeAt(0);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _trackStorage = TrackStorage(_distanceCalc, _log, () => mounted);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
        systemNavigationBarContrastEnforced: false,
      ),
    );
    _log('App started');
    _locate();
    if (!kIsWeb) {
      _trackStorage.loadSavedRecordings();
      _trackStorage.checkAutoSaveRecovery();
    }
    _initCacheDir();
    _safetyTimer = Timer(const Duration(seconds: 20), () {
      if (mounted && !_located && !_failed) {
        _log('Location safety timeout: forcing failed');
        setState(() => _failed = true);
      }
    });
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _locSub?.cancel();
    _timer?.cancel();
    _autoSaveTimer?.cancel();
    _simTimer?.cancel();
    _safetyTimer?.cancel();
    _exitTipTimer?.cancel();
    _compassSub?.cancel();
    _editController.dispose();
    super.dispose();
  }

  Future<void> _locate() async {
    setState(() => _failed = false);
    _log('Locating...');

    final service = await Geolocator.isLocationServiceEnabled();
    _log('Location service enabled: $service');
    if (!service) {
      _log('Location service disabled', error: 'turn on GPS');
      if (!mounted) return;
      setState(() => _failed = true);
      return;
    }

    var perm = await Geolocator.checkPermission();
    _log('Permission status: $perm');
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission().timeout(
        const Duration(seconds: 10),
      );
      _log('Permission after request: $perm');
      if (perm == LocationPermission.denied) {
        _log('Permission denied by user');
        if (!mounted) return;
        setState(() => _failed = true);
        return;
      }
    }
    if (perm == LocationPermission.deniedForever) {
      _log('Permission denied forever');
      if (!mounted) return;
      setState(() => _failed = true);
      return;
    }

    try {
      _log('Requesting position...');
      final position = await Geolocator.getCurrentPosition(
        locationSettings: _locationSettings(),
      ).timeout(const Duration(seconds: 15));
      _log(
        'Position: ${position.latitude}, ${position.longitude} accuracy=${position.accuracy}m',
      );
      if (!mounted) return;
      setState(() {
        _center = LatLng(position.latitude, position.longitude);
        _accuracy = position.accuracy;
        _located = true;
        _failed = false;
      });
      _moveMapWhenReady(_center, 18);
      _startLocationUpdates();
      _startCompass();
    } catch (e, st) {
      _log('Position error', error: '$e\n$st');
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  void _moveMapWhenReady(LatLng target, double zoom) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        _mapController.move(target, zoom);
      } catch (_) {
        // Map not mounted yet; initialCenter/initialZoom already place the view.
      }
    });
  }

  void _startLocationUpdates() {
    _locSub?.cancel();
    _locSub =
        Geolocator.getPositionStream(
          locationSettings: _locationSettings(
            distanceFilter: 5,
            streaming: true,
          ),
        ).listen((pos) {
          if (!mounted || _recording) return;
          setState(() {
            _center = LatLng(pos.latitude, pos.longitude);
            _accuracy = pos.accuracy;
          });
        });
  }

  void _startCompass() {
    _compassSub?.cancel();
    _compassSub = FlutterCompass.events?.listen((event) {
      if (!mounted) return;
      if (event.heading != null) {
        setState(() => _heading = event.heading!);
      }
    });
  }

  void _stopLocationUpdates() {
    _locSub?.cancel();
    _locSub = null;
  }

  void _toggleDebugSim() {
    setState(() {
      _debugSim = !_debugSim;
      if (!_debugSim) {
        _simTimer?.cancel();
        _simTimer = null;
        _simPos = null;
      } else {
        _simPos = _center;
        _startSimTimer();
      }
    });
  }

  void _startSimTimer() {
    _simTimer?.cancel();
    _simTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_debugSim) return;
      final lat = _simPos!.latitude;
      final lng =
          _simPos!.longitude + 5.0 / (111320.0 * math.cos(lat * math.pi / 180));
      _simPos = LatLng(lat, lng);
      if (_recording) {
        final now = DateTime.now();
        final last = _track.last;
        final d = _distanceCalc.as(LengthUnit.Meter, last.point, _simPos!);
        final total = last.totalDistance + d;
        setState(() {
          _track.add(
            TrackPoint(_simPos!, now, total, segment: _currentSegment),
          );
        });
      }
      setState(() {
        _center = _simPos!;
        if (!_recording) _located = true;
      });
    });
  }

  void _toggleRecording() {
    if (_recording) {
      _stopRecording();
    } else {
      _startRecording();
    }
  }

  LocationSettings _locationSettings({
    int distanceFilter = 0,
    bool streaming = false,
    bool foreground = false,
  }) {
    if (!kIsWeb && Platform.isAndroid) {
      return AndroidSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: distanceFilter,
        forceLocationManager: true,
        timeLimit: streaming ? null : const Duration(seconds: 15),
        foregroundNotificationConfig: foreground
            ? const ForegroundNotificationConfig(
                notificationText: 'Navi 正在记录轨迹',
                notificationTitle: '跟踪记录中',
                enableWifiLock: true,
              )
            : null,
      );
    }
    return LocationSettings(
      accuracy: LocationAccuracy.best,
      distanceFilter: distanceFilter,
      timeLimit: streaming ? null : const Duration(seconds: 15),
    );
  }

  void _startRecording() {
    _stopLocationUpdates();
    _track.clear();
    _elapsedSeconds = 0;
    _currentSegment = 0;

    if (_debugSim) {
      final now = DateTime.now();
      _track.add(TrackPoint(_center, now, 0));
      _startSimTimer();
    } else {
      _posSub =
          Geolocator.getPositionStream(
            locationSettings: _locationSettings(
              distanceFilter: 2,
              streaming: true,
              foreground: true,
            ),
          ).listen(
            (pos) {
              if (!mounted) return;
              try {
                final p = LatLng(pos.latitude, pos.longitude);
                if (_track.isEmpty) {
                  setState(() {
                    _track.add(
                      TrackPoint(
                        p,
                        DateTime.now(),
                        0,
                        segment: _currentSegment,
                      ),
                    );
                  });
                  return;
                }
                final last = _track.last;
                final d = _distanceCalc.as(LengthUnit.Meter, last.point, p);
                final total = last.totalDistance + d;
                final gap = pos.timestamp.difference(last.time);
                if (gap.inSeconds > 10 || d > 1000) {
                  _currentSegment++;
                  _log('GPS gap detected, new segment $_currentSegment');
                }
                setState(() {
                  _track.add(
                    TrackPoint(
                      p,
                      pos.timestamp,
                      total,
                      segment: _currentSegment,
                    ),
                  );
                });
              } catch (e) {
                _log('Stream position error', error: e);
              }
            },
            onError: (e) {
              _log('Stream error', error: e);
            },
          );
    }

    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsedSeconds++);
    });

    _autoSaveTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted || !_recording || _track.length < 2) return;
      _trackStorage.autoSaveNow(_track);
    });

    setState(() => _recording = true);
  }

  void _stopRecording() {
    _posSub?.cancel();
    _posSub = null;
    _timer?.cancel();
    _timer = null;
    _autoSaveTimer?.cancel();
    _autoSaveTimer = null;
    _simTimer?.cancel();
    setState(() => _recording = false);
    _startLocationUpdates();
    if (_track.length >= 2) _trackStorage.saveRecording(_track);
    _trackStorage.deleteAutoSave();
  }

  Future<void> _initCacheDir() async {
    _cacheDir = await initTileCacheDir(_tileSourceIndex);
  }

  Future<void> _switchTileSource(int index) async {
    if (index == _tileSourceIndex) return;
    _cancelDownload();
    setState(() => _tileSourceIndex = index);
    _cacheDir = await initTileCacheDir(index);
  }

  Future<void> _startDownload() async {
    if (_downloading) return;
    setState(() {
      _downloading = true;
      _downloadCancel = false;
      _downloadProgress = 0;
      _downloadTotal = 0;
    });
    final center = _mapController.camera.center;
    final zoom = _mapController.camera.zoom.round();
    final (_, urlTemplate, subdomains, _) = tileSources[_tileSourceIndex];
    final gcjCenter = _forMap(center);
    final allTasks = computeTileCoords(
      gcjCenter.latitude,
      gcjCenter.longitude,
      zoom,
      1000.0,
    );
    final tasks = <TileCoord>[];
    for (final t in allTasks) {
      if (!File(tileCachePath(_cacheDir!, t.z, t.x, t.y)).existsSync()) {
        tasks.add(t);
      }
    }
    if (tasks.isEmpty) {
      _log('下载结束: 0/0 张 (全部已缓存)');
      if (mounted) {
        setState(() {
          _downloading = false;
        });
      }
      return;
    }
    _downloadTotal = tasks.length;
    int failed = 0;
    final retryList = <TileCoord>[];
    for (int i = 0; i < tasks.length; i++) {
      if (_downloadCancel) break;
      final ok = await downloadTile(
        _cacheDir!,
        urlTemplate,
        subdomains,
        tasks[i].z,
        tasks[i].x,
        tasks[i].y,
      );
      if (!ok) {
        failed++;
        retryList.add(tasks[i]);
      }
      if (mounted) setState(() => _downloadProgress = i + 1);
    }
    if (!_downloadCancel && retryList.isNotEmpty) {
      for (final t in retryList) {
        if (_downloadCancel) break;
        final ok = await downloadTile(
          _cacheDir!,
          urlTemplate,
          subdomains,
          t.z,
          t.x,
          t.y,
        );
        if (ok) failed--;
      }
    }
    final total = tasks.length;
    if (mounted) {
      setState(() {
        _downloading = false;
        _downloadProgress = 0;
        _downloadTotal = 0;
      });
      _log('下载结束: ${total - failed}/$total 张 (失败 $failed 张)');
    }
  }

  void _cancelDownload() => setState(() => _downloadCancel = true);

  Future<void> _loadRecording(SavedRecording rec) async {
    final pts = await _trackStorage.loadRecording(rec);
    if (mounted && pts.isNotEmpty) {
      setState(() {
        _loadedTrack = pts;
        _loadedTrackName = rec.name;
      });
      _log('Loaded track: ${rec.name}');
    }
  }

  Future<void> _deleteRecording(SavedRecording rec) async {
    await _trackStorage.deleteRecording(rec);
    if (_loadedTrackName == rec.name) {
      setState(() {
        _loadedTrack = null;
        _loadedTrackName = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing =
        (_waypointMode && _editingWaypointIndex >= 0) ||
        _editingSavedSetIndex >= 0;
    return Stack(
      children: [
        PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) return;
            final now = DateTime.now();
            if (_lastBackPress != null &&
                now.difference(_lastBackPress!) < const Duration(seconds: 3)) {
              SystemNavigator.pop();
              return;
            }
            _lastBackPress = now;
            _exitTipTimer?.cancel();
            setState(() => _showExitTip = true);
            _exitTipTimer = Timer(const Duration(seconds: 2), () {
              if (mounted) setState(() => _showExitTip = false);
            });
          },
          child: Scaffold(
            backgroundColor: NaviColors.bg,
            body: Stack(
              children: [
                if (_located || _failed)
                  FlutterMap(
                    mapController: _mapController,
                    options: MapOptions(
                      backgroundColor: NaviColors.bg,
                      initialCenter: _center,
                      initialZoom: _located ? 18 : (_failed ? 2 : 16),
                      crs: _usingGcj02 ? Gcj02Crs() : Epsg3857(),
                      interactionOptions: const InteractionOptions(
                        flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                      ),
                      onTap: _eraserMode
                          ? (tapPos, latlng) {
                              _eraseMeasurement(latlng);
                            }
                          : null,
                      onMapEvent: (ev) {
                        if (ev is MapEventMoveEnd ||
                            ev is MapEventFlingAnimationEnd ||
                            ev is MapEventScrollWheelZoom) {
                          setState(() => _cameraVersion++);
                        }
                      },
                    ),
                    children: [
                      if (_cartographicMode)
                        ColorFiltered(
                          colorFilter: const ColorFilter.matrix(<double>[
                            0.15,
                            0.45,
                            0.06,
                            0,
                            28,
                            0.15,
                            0.45,
                            0.06,
                            0,
                            34,
                            0.16,
                            0.48,
                            0.07,
                            0,
                            42,
                            0,
                            0,
                            0,
                            1,
                            0,
                          ]),
                          child: _buildTileLayer(),
                        )
                      else
                        _buildTileLayer(),
                      if (_cartographicMode) _buildGridLayer(),
                      if (_located && !_recording) _buildLocationMarker(),
                      if (_track.length >= 2) _buildTrackPolyline(),
                      if (_track.length >= 2)
                        MarkerLayer(markers: _buildTrackLabels()),
                      if (_loadedTrack != null &&
                          _loadedTrack!.length >= 2) ...[
                        _buildLoadedTrackPolyline(),
                        MarkerLayer(markers: _buildLoadedTrackLabels()),
                        if (_loadedTrack!.isNotEmpty)
                          _buildLoadedTrackEndpoints(),
                      ],
                      if (_waypoints.length >= 2) _buildWaypointLines(),
                      if (_waypointMode && _waypoints.isNotEmpty)
                        _buildWaypointPreview(),
                      if (_waypoints.length >= 2)
                        MarkerLayer(markers: _buildWaypointLabels()),
                      if (_waypoints.isNotEmpty) _buildWaypointLayer(),
                      if (_measurements.isNotEmpty) _buildMeasurementPolyline(),
                      if (_measurements.isNotEmpty)
                        MarkerLayer(markers: _buildMeasurementLabels()),
                      if (_measuring &&
                          _measureStart != null &&
                          _measureStart != _mapController.camera.center) ...[
                        _buildDrawArrowPolyline(),
                        MarkerLayer(markers: _buildDrawArrowLabels()),
                      ],
                      for (int s = 0; s < _savedWaypoints.length; s++) ...[
                        _buildSavedWaypointLines(s),
                        MarkerLayer(markers: _buildSavedWaypointLabels(s)),
                        _buildSavedWaypointLayer(s),
                      ],
                    ],
                  )
                else
                  _buildLoadingState(),
                _buildTopBar(),
                if (_measureMode || _waypointMode) ...[
                  _buildCrosshair(),
                  Positioned(
                    top: MediaQuery.of(context).size.height / 2 + 26,
                    left: 0,
                    right: 0,
                    child: _buildCrosshairLabels(),
                  ),
                ],
                _buildRightControls(),
                _buildBottomArea(),
                if (_showLogs) _buildLogPanel(),
                IgnorePointer(
                  child: Center(
                    child: AnimatedOpacity(
                      opacity: _showExitTip ? 1 : 0,
                      duration: const Duration(milliseconds: 250),
                      child: const GlassPanel(
                        padding: EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 10,
                        ),
                        radius: 12,
                        child: Text(
                          '再按一次退出',
                          style: TextStyle(color: Colors.white70, fontSize: 13),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (editing) _buildWaypointEditPanel(),
      ],
    );
  }

  Widget _buildWaypointEditPanel() {
    final isSaved = _editingSavedSetIndex >= 0;
    final wp = isSaved
        ? _savedWaypoints[_editingSavedSetIndex][_editingSavedIndex]
        : _waypoints[_editingWaypointIndex];
    if (_editController.text != wp.name) {
      _editController.text = wp.name;
    }
    final p = wp.point;
    final coords =
        '${toDms(p.latitude, isLat: true)}   ${toDms(p.longitude, isLat: false)}';
    final keyboardInset = MediaQuery.of(context).viewInsets.bottom;

    void close() => setState(() {
      _editingWaypointIndex = -1;
      _editingSavedSetIndex = -1;
      _editingSavedIndex = -1;
    });

    return Positioned.fill(
      child: Stack(
        children: [
          GestureDetector(
            onTap: close,
            behavior: HitTestBehavior.opaque,
            child: Container(color: const Color(0x66000000)),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 16 + keyboardInset,
            child: SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                    decoration: BoxDecoration(
                      color: NaviColors.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: NaviColors.divider),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x77000000),
                          blurRadius: 24,
                          offset: Offset(0, 10),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isSaved
                                        ? '已保存路径点 ${_editingSavedIndex + 1}'
                                        : '路径点 ${_editingWaypointIndex + 1}',
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    coords,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: NaviColors.textDim,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: '关闭',
                              icon: const Icon(Icons.close_rounded, size: 20),
                              onPressed: close,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _editController,
                          autofocus: true,
                          style: const TextStyle(fontSize: 14),
                          decoration: const InputDecoration(
                            hintText: '输入路径点名称',
                          ),
                          onChanged: (v) {
                            final updated = wp.copyWith(name: v);
                            if (isSaved) {
                              _savedWaypoints[_editingSavedSetIndex][_editingSavedIndex] =
                                  updated;
                            } else {
                              _waypoints[_editingWaypointIndex] = updated;
                            }
                            setState(() {});
                          },
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            if (_waypointMode) ...[
                              Expanded(
                                child: FilledButton.icon(
                                  onPressed: () => setState(() {
                                    final moved = wp.copyWith(
                                      point: _mapController.camera.center,
                                    );
                                    if (isSaved) {
                                      _savedWaypoints[_editingSavedSetIndex][_editingSavedIndex] =
                                          moved;
                                    } else {
                                      _waypoints[_editingWaypointIndex] = moved;
                                    }
                                  }),
                                  icon: const Icon(
                                    Icons.gps_fixed_rounded,
                                    size: 17,
                                  ),
                                  label: const Text('移到十字准星'),
                                ),
                              ),
                              const SizedBox(width: 10),
                            ],
                            Expanded(
                              child: OutlinedButton(
                                onPressed: close,
                                child: const Text('完成'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  LatLng get _mapCenter {
    try {
      return _mapController.camera.center;
    } catch (_) {
      return _center;
    }
  }

  double get _mapZoom {
    try {
      return _mapController.camera.zoom;
    } catch (_) {
      return _located ? 18 : 2;
    }
  }

  String _fmtLatLng(LatLng p) =>
      '${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)}';

  Widget _buildLoadingState() {
    return Container(
      color: NaviColors.bg,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                color: NaviColors.primarySoft,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: NaviColors.primary.withValues(alpha: 0.35),
                ),
              ),
              child: const Icon(
                Icons.explore_rounded,
                size: 30,
                color: NaviColors.primary,
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              'Navi',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '正在获取卫星定位…',
              style: TextStyle(fontSize: 12, color: NaviColors.textDim),
            ),
            const SizedBox(height: 22),
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 400),
                        child: _buildLocationPill(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  MapIconButton(
                    icon: Icons.tune_rounded,
                    tooltip: '工具',
                    size: 48,
                    iconSize: 21,
                    onPressed: _showToolsSheet,
                  ),
                  const SizedBox(width: 8),
                  MapIconButton(
                    icon: Icons.layers_outlined,
                    tooltip: '图层与离线地图',
                    size: 48,
                    iconSize: 21,
                    onPressed: _showLayersSheet,
                  ),
                ],
              ),
              if (_loadedTrack != null) ...[
                const SizedBox(height: 8),
                _buildLoadedTrackBar(),
              ],
              if (_downloading) ...[
                const SizedBox(height: 8),
                _buildDownloadProgress(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocationPill() {
    final loc = _mapCenter;
    final tint = _located
        ? NaviColors.primary
        : (_failed ? NaviColors.danger : NaviColors.primary);
    final title = _located ? _fmtLatLng(loc) : '等待定位信号';
    final status = !_located
        ? (_failed ? '定位不可用 · 点按重试' : '正在获取位置…')
        : '${tileSources[_tileSourceIndex].$1}'
              '${_accuracy != null ? ' · ±${_accuracy!.toStringAsFixed(0)}m' : ''}';
    final leadIcon = _located
        ? Icons.location_on_rounded
        : (_failed
              ? Icons.location_off_rounded
              : Icons.location_searching_rounded);

    return Container(
      decoration: BoxDecoration(
        color: NaviColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NaviColors.divider),
        boxShadow: const [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _recording ? null : _locate,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: IntrinsicWidth(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: tint.withValues(alpha: 0.16),
                    ),
                    child: Icon(leadIcon, size: 17, color: tint),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.1,
                            color: _located
                                ? NaviColors.text
                                : NaviColors.textDim,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: NaviColors.textDim,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_located && _accuracy != null)
                    Container(
                      margin: const EdgeInsets.only(left: 6),
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: NaviColors.success,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: NaviColors.success.withValues(alpha: 0.5),
                            blurRadius: 6,
                          ),
                        ],
                      ),
                    ),
                  if (_recording)
                    Container(
                      margin: const EdgeInsets.only(left: 8),
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                        color: NaviColors.danger,
                        shape: BoxShape.circle,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRightControls() {
    if (!_located && !_failed) return const SizedBox.shrink();
    // Short (landscape phone) layouts rely on pinch-zoom instead.
    if (MediaQuery.of(context).size.height < 560) {
      return const SizedBox.shrink();
    }
    return Positioned(
      top: 0,
      bottom: 190,
      right: 12,
      child: SafeArea(
        child: Align(
          alignment: Alignment.centerRight,
          child: GlassPanel(
            padding: EdgeInsets.zero,
            radius: 14,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _zoomButton(
                  Icons.add_rounded,
                  '放大',
                  _mapZoom >= 19 ? null : () => _zoomBy(1),
                ),
                Container(width: 22, height: 1, color: NaviColors.divider),
                _zoomButton(
                  Icons.remove_rounded,
                  '缩小',
                  _mapZoom <= 2 ? null : () => _zoomBy(-1),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _zoomButton(IconData icon, String tip, VoidCallback? onTap) {
    return Tooltip(
      message: tip,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 42,
            height: 42,
            child: Icon(
              icon,
              size: 20,
              color: onTap == null ? NaviColors.textFaint : NaviColors.text,
            ),
          ),
        ),
      ),
    );
  }

  void _zoomBy(double delta) {
    try {
      final cam = _mapController.camera;
      _mapController.move(cam.center, (cam.zoom + delta).clamp(2.0, 19.0));
      setState(() => _cameraVersion++);
    } catch (_) {}
  }

  void _onLocateTap() {
    if (!_located) {
      _locate();
      return;
    }
    final target = (_recording && _track.isNotEmpty)
        ? _track.last.point
        : _center;
    _moveMapWhenReady(target, math.max(_mapZoom, 16));
    setState(() => _cameraVersion++);
  }

  Widget _buildBottomArea() {
    return Positioned(
      left: 12,
      right: 12,
      bottom: 0,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [_buildScaleBar(), const Spacer(), _buildLocateFab()],
              ),
              const SizedBox(height: 10),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, animation) {
                      return FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, 0.08),
                            end: Offset.zero,
                          ).animate(animation),
                          child: child,
                        ),
                      );
                    },
                    child: _buildActivePanel(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActivePanel() {
    if (_recording) return _buildRecordingPanel();
    if (_waypointMode) return _buildWaypointPanel();
    if (_measureMode) return _buildMeasurePanel();
    return _buildDefaultBar();
  }

  Widget _buildDefaultBar() {
    return GlassPanel(
      padding: const EdgeInsets.all(6),
      radius: 20,
      child: Row(
        children: [
          _BottomNavItem(
            icon: Icons.fiber_manual_record_rounded,
            label: '记录',
            color: NaviColors.danger,
            labelColor: NaviColors.text,
            onTap: _toggleRecording,
          ),
          _BottomNavItem(
            icon: Icons.straighten_rounded,
            label: '测量',
            onTap: () => setState(() {
              _measureMode = true;
              _waypointMode = false;
              _eraserMode = false;
              _measuring = false;
              _measureStart = null;
            }),
          ),
          _BottomNavItem(
            icon: Icons.add_location_alt_outlined,
            label: '标点',
            onTap: () => setState(() {
              _waypointMode = true;
              _measureMode = false;
              _eraserMode = false;
              _measuring = false;
              _measureStart = null;
            }),
          ),
          _BottomNavItem(
            icon: Icons.route_rounded,
            label: '轨迹',
            color: _loadedTrack != null ? NaviColors.load : null,
            onTap: _showSavedTracksSheet,
          ),
        ],
      ),
    );
  }

  Widget _buildRecordingPanel() {
    final dist = _track.isNotEmpty ? _track.last.totalDistance : 0.0;
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      radius: 20,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: NaviColors.danger,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: NaviColors.danger.withValues(alpha: 0.6),
                      blurRadius: 7,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Text(
                '正在记录',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              Text(
                '${_track.length} 点',
                style: const TextStyle(fontSize: 11, color: NaviColors.textDim),
              ),
              const SizedBox(width: 4),
              MapIconButton(
                icon: Icons.route_rounded,
                tooltip: '路线标点',
                size: 34,
                iconSize: 17,
                active: _waypointMode,
                onPressed: _toggleQuickWaypoint,
              ),
              const SizedBox(width: 6),
              MapIconButton(
                icon: Icons.straighten_rounded,
                tooltip: '距离测量',
                size: 34,
                iconSize: 17,
                active: _measureMode,
                onPressed: _toggleQuickMeasure,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: StatValue(
                  label: '时长',
                  value: fmtDuration(_elapsedSeconds),
                  large: true,
                ),
              ),
              Container(width: 1, height: 34, color: NaviColors.divider),
              const SizedBox(width: 16),
              Expanded(
                child: StatValue(
                  label: '距离',
                  value: fmtDistance(dist),
                  large: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_waypointMode || _measureMode) _buildRecordingQuickActions(),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: NaviColors.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: _toggleRecording,
              icon: const Icon(Icons.stop_rounded, size: 20),
              label: const Text('停止并保存'),
            ),
          ),
        ],
      ),
    );
  }

  void _toggleQuickWaypoint() => setState(() {
    _waypointMode = !_waypointMode;
    if (_waypointMode) {
      _measureMode = false;
      _measuring = false;
      _measureStart = null;
      _eraserMode = false;
    } else {
      _editingWaypointIndex = -1;
    }
  });

  void _toggleQuickMeasure() => setState(() {
    _measureMode = !_measureMode;
    if (_measureMode) {
      _waypointMode = false;
      _editingWaypointIndex = -1;
    } else {
      _measuring = false;
      _measureStart = null;
      _eraserMode = false;
    }
  });

  Widget _buildRecordingQuickActions() {
    if (_waypointMode) {
      return Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 38,
              child: FilledButton.icon(
                onPressed: () => setState(
                  () => _waypoints.add(Waypoint(_mapController.camera.center)),
                ),
                icon: const Icon(Icons.add_location_alt_rounded, size: 17),
                label: const Text('添加标点'),
              ),
            ),
          ),
          const SizedBox(width: 8),
          MapIconButton(
            icon: Icons.undo_rounded,
            tooltip: '撤销上一个点',
            size: 38,
            iconSize: 18,
            onPressed: _waypoints.isEmpty
                ? null
                : () => setState(() => _waypoints.removeLast()),
          ),
          const SizedBox(width: 8),
          MapIconButton(
            icon: Icons.save_rounded,
            tooltip: '保存当前路径',
            size: 38,
            iconSize: 18,
            onPressed: _waypoints.length < 2
                ? null
                : () => setState(() {
                    _savedWaypoints.add(List.from(_waypoints));
                    _waypoints.clear();
                  }),
          ),
        ],
      );
    }
    if (_measureMode) {
      return Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 38,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: NaviColors.warn,
                  foregroundColor: const Color(0xFF1A1200),
                ),
                onPressed: _toggleDrawing,
                icon: Icon(
                  _measuring ? Icons.check_rounded : Icons.draw_rounded,
                  size: 17,
                ),
                label: Text(_measuring ? '结束绘制' : '绘制线段'),
              ),
            ),
          ),
          const SizedBox(width: 8),
          MapIconButton(
            icon: Icons.auto_fix_high_rounded,
            tooltip: '擦除线段',
            size: 38,
            iconSize: 18,
            active: _eraserMode,
            onPressed: () => setState(() => _eraserMode = !_eraserMode),
          ),
          const SizedBox(width: 8),
          MapIconButton(
            icon: Icons.delete_sweep_rounded,
            tooltip: '清空全部',
            size: 38,
            iconSize: 18,
            onPressed: _measurements.isEmpty
                ? null
                : () => setState(() {
                    _measurements.clear();
                    _measuring = false;
                    _measureStart = null;
                    _eraserMode = false;
                  }),
          ),
        ],
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildWaypointPanel() {
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 14),
      radius: 20,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: NaviColors.primarySoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.route_rounded,
                  size: 16,
                  color: NaviColors.primary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '路线标点',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_waypoints.length} 个点 · ${fmtDistance(_waypointTotalDistance())}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: NaviColors.textDim,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '退出标点',
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: _exitWaypointMode,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: FilledButton.icon(
                    onPressed: () => setState(
                      () => _waypoints.add(
                        Waypoint(_mapController.camera.center),
                      ),
                    ),
                    icon: const Icon(Icons.add_location_alt_rounded, size: 19),
                    label: const Text('添加标点'),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              MapIconButton(
                icon: Icons.undo_rounded,
                tooltip: '撤销上一个点',
                onPressed: _waypoints.isEmpty
                    ? null
                    : () => setState(() => _waypoints.removeLast()),
              ),
              const SizedBox(width: 8),
              MapIconButton(
                icon: Icons.save_rounded,
                tooltip: '保存当前路径',
                active: false,
                onPressed: _waypoints.length < 2
                    ? null
                    : () => setState(() {
                        _editingWaypointIndex = -1;
                        _savedWaypoints.add(List.from(_waypoints));
                        _waypoints.clear();
                      }),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _exitWaypointMode() => setState(() {
    _waypointMode = false;
    _editingWaypointIndex = -1;
    _waypoints.clear();
  });

  double get _measureTotal {
    double total = 0;
    for (final m in _measurements) {
      total += _distanceCalc.as(LengthUnit.Meter, m.from, m.to);
    }
    return total;
  }

  Widget _buildMeasurePanel() {
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 14),
      radius: 20,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: NaviColors.warnSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.straighten_rounded,
                  size: 16,
                  color: NaviColors.warn,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '距离测量',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_measurements.length} 条 · ${fmtDistance(_measureTotal)}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: NaviColors.textDim,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '退出测量',
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: _exitMeasureMode,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: NaviColors.warn,
                      foregroundColor: const Color(0xFF1A1200),
                    ),
                    onPressed: _toggleDrawing,
                    icon: Icon(
                      _measuring ? Icons.check_rounded : Icons.draw_rounded,
                      size: 19,
                    ),
                    label: Text(_measuring ? '结束绘制' : '绘制线段'),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              MapIconButton(
                icon: Icons.auto_fix_high_rounded,
                tooltip: '擦除线段',
                active: _eraserMode,
                onPressed: () => setState(() => _eraserMode = !_eraserMode),
              ),
              const SizedBox(width: 8),
              MapIconButton(
                icon: Icons.delete_sweep_rounded,
                tooltip: '清空全部',
                onPressed: _measurements.isEmpty
                    ? null
                    : () => setState(() {
                        _measurements.clear();
                        _measuring = false;
                        _measureStart = null;
                        _eraserMode = false;
                      }),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _toggleDrawing() {
    setState(() {
      if (_measuring) {
        final center = _mapController.camera.center;
        if (_measureStart != center) {
          _measurements.add(Measurement(_measureStart!, center));
        }
        _measuring = false;
        _measureStart = null;
      } else {
        _measuring = true;
        _eraserMode = false;
        _measureStart = _mapController.camera.center;
      }
    });
  }

  void _exitMeasureMode() => setState(() {
    _measureMode = false;
    _eraserMode = false;
    _measuring = false;
    _measureStart = null;
  });

  Widget _buildLocateFab() {
    final busy = !_located && !_failed;
    final error = _failed && !_located;
    return Tooltip(
      message: error ? '重新定位' : '回到当前位置',
      child: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: error ? NaviColors.surfaceAlt : NaviColors.primary,
          border: Border.all(color: Colors.white24),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 16,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _onLocateTap,
            child: Center(
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(
                      Icons.my_location_rounded,
                      size: 23,
                      color: Colors.white,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildScaleBar() {
    final lat = _mapCenter.latitude;
    final mPerPx =
        156543.03392 * math.cos(lat * math.pi / 180) / math.pow(2.0, _mapZoom);
    const targetPx = 64.0;
    const steps = <double>[
      1,
      2,
      5,
      10,
      20,
      50,
      100,
      200,
      500,
      1000,
      2000,
      5000,
      10000,
      20000,
      50000,
      100000,
      200000,
      500000,
      1000000,
    ];
    double meters = steps.first;
    for (final s in steps) {
      if (s <= mPerPx * targetPx) meters = s;
    }
    final label = meters >= 1000
        ? '${(meters / 1000).toStringAsFixed(meters >= 10000 ? 0 : 1)} km'
        : '${meters.toStringAsFixed(0)} m';
    return ScaleBar(label: label, width: (meters / mPerPx).clamp(26.0, 90.0));
  }

  Widget _buildTrackPolyline() {
    final simplified = _simplifyTrack(_track);
    final points = simplified.map((t) => t.point).toList();
    return PolylineLayer(
      polylines: [
        Polyline(
          points: points,
          color: const Color(0x99000000),
          strokeWidth: 8,
        ),
        Polyline(points: points, color: NaviColors.track, strokeWidth: 4.5),
      ],
    );
  }

  List<TrackPoint> _simplifyTrack(List<TrackPoint> pts) {
    if (pts.length <= 500) return pts;
    final step = pts.length ~/ 500;
    final result = <TrackPoint>[pts.first];
    for (int i = 1; i < pts.length - 1; i++) {
      if (i % step == 0) result.add(pts[i]);
    }
    result.add(pts.last);
    return result;
  }

  List<Marker> _buildTrackLabels() {
    final labels = <Marker>[];
    final zoom = _mapController.camera.zoom;
    if (zoom < 12) return labels;
    final pts = _simplifyTrack(_track);
    int prevIdx = 0;
    LatLng? prevLabelPoint;
    for (int i = 0; i < pts.length; i++) {
      final t = pts[i];
      final d = pts[i].totalDistance - pts[prevIdx].totalDistance;
      final td = t.time.difference(pts[prevIdx].time);
      if (i == 0 || (d >= 100 || td.inSeconds >= 30 || i == pts.length - 1)) {
        if (prevLabelPoint != null &&
            _screenDistance(prevLabelPoint, t.point) < 80 &&
            i != pts.length - 1) {
          prevIdx = i;
          continue;
        }
        final dur = fmtTime(t.time);
        final dist = fmtDistance(t.totalDistance);
        labels.add(
          Marker(
            point: t.point,
            width: 140,
            height: 16,
            child: strokeText(
              '$dur  $dist',
              fill: Colors.yellowAccent,
              fontSize: 10,
            ),
          ),
        );
        prevIdx = i;
        prevLabelPoint = t.point;
      }
    }
    return labels;
  }

  Widget _buildLoadedTrackEndpoints() {
    final pts = _loadedTrack!;
    final start = pts.first;
    final end = pts.last;
    final total = pts.last.totalDistance;
    return MarkerLayer(
      markers: [
        Marker(
          point: start.point,
          width: 120,
          height: 44,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 18),
              Container(
                decoration: BoxDecoration(
                  color: Colors.green,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
                width: 14,
                height: 14,
              ),
              strokeText(
                '起点  ${fmtDuration(0)}',
                fill: Colors.green,
                fontSize: 9,
              ),
            ],
          ),
        ),
        Marker(
          point: end.point,
          width: 120,
          height: 44,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 18),
              Container(
                decoration: BoxDecoration(
                  color: Colors.red,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
                width: 14,
                height: 14,
              ),
              strokeText(
                '终点  ${fmtDistance(total)}',
                fill: Colors.red,
                fontSize: 9,
              ),
            ],
          ),
        ),
      ],
    );
  }

  double _gridSpacingM() {
    final z = _mapController.camera.zoom;
    if (z >= 20) return 1;
    if (z >= 17) return 10;
    if (z >= 13) return 100;
    if (z >= 10) return 1000;
    if (z >= 6) return 10000;
    return 100000;
  }

  PolylineLayer _buildGridLayer() {
    final camera = _mapController.camera;
    if (camera.zoom < 8) return PolylineLayer(polylines: []);
    final bounds = camera.visibleBounds;
    final spacingM = _gridSpacingM();
    final origin = _gridOrigin;
    final oLat = origin?.latitude ?? 0.0;
    final oLng = origin?.longitude ?? 0.0;
    final latDeg = spacingM / 111320.0;
    final refLat = (camera.center.latitude / latDeg).round() * latDeg;
    final lngDeg = spacingM / (111320.0 * math.cos(refLat * math.pi / 180));

    final lines = <Polyline>[];

    double lat = oLat;
    while (lat >= bounds.south) {
      lat -= latDeg;
    }
    lat += latDeg;
    while (lat <= bounds.north) {
      final distM = ((lat - oLat) * 111320.0).round().abs();
      final major = distM % (spacingM * 10).round() == 0;
      lines.add(
        Polyline(
          points: [LatLng(lat, bounds.west), LatLng(lat, bounds.east)],
          color: Colors.white30,
          strokeWidth: major ? 2.5 : 1.0,
        ),
      );
      lat += latDeg;
    }

    double lng = oLng;
    while (lng >= bounds.west) {
      lng -= lngDeg;
    }
    lng += lngDeg;
    while (lng <= bounds.east) {
      final distM = ((lng - oLng) * 111320.0 * math.cos(refLat * math.pi / 180))
          .round()
          .abs();
      final major = distM % (spacingM * 10).round() == 0;
      lines.add(
        Polyline(
          points: [LatLng(bounds.south, lng), LatLng(bounds.north, lng)],
          color: Colors.white30,
          strokeWidth: major ? 2.5 : 1.0,
        ),
      );
      lng += lngDeg;
    }

    return PolylineLayer(polylines: lines);
  }

  TileLayer _buildTileLayer() {
    final (_, urlTemplate, subdomains, _) = tileSources[_tileSourceIndex];
    return TileLayer(
      urlTemplate: urlTemplate,
      subdomains: subdomains,
      evictErrorTileStrategy: EvictErrorTileStrategy.dispose,
    );
  }

  Widget _buildDownloadProgress() {
    final ratio = _downloadTotal > 0
        ? _downloadProgress / _downloadTotal
        : null;
    final percent = ratio != null
        ? '${(ratio * 100).toStringAsFixed(0)}%'
        : '准备中';
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(
                Icons.download_rounded,
                size: 16,
                color: NaviColors.primary,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '正在下载离线地图',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
              Text(
                percent,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: NaviColors.primary,
                ),
              ),
              IconButton(
                tooltip: '取消下载',
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: _cancelDownload,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 4,
                backgroundColor: NaviColors.divider,
                color: NaviColors.primary,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              children: [
                Text(
                  '$_downloadProgress / $_downloadTotal 张',
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: NaviColors.textDim,
                  ),
                ),
                const Spacer(),
                const Text(
                  '当前视野 · 缩放级别附近',
                  style: TextStyle(fontSize: 10.5, color: NaviColors.textFaint),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadedTrackBar() {
    final dist = (_loadedTrack?.isNotEmpty ?? false)
        ? _loadedTrack!.last.totalDistance
        : 0.0;
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: NaviColors.loadSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.route_rounded,
              size: 16,
              color: NaviColors.load,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '已加载轨迹',
                  style: TextStyle(fontSize: 10, color: NaviColors.textDim),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_loadedTrackName ?? ''} · ${fmtDistance(dist)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '移除轨迹',
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: () => setState(() {
              _loadedTrack = null;
              _loadedTrackName = null;
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadedTrackPolyline() {
    return PolylineLayer(
      polylines: buildSegmentPolylines(_loadedTrack!, loadedSegmentColors),
    );
  }

  List<Marker> _buildLoadedTrackLabels() {
    final pts = _loadedTrack!;
    final labels = <Marker>[];
    final zoom = _mapController.camera.zoom;
    int prevIdx = 0;
    LatLng? prevLabelPoint;
    for (int i = 0; i < pts.length; i++) {
      final t = pts[i];
      final d = pts[i].totalDistance - pts[prevIdx].totalDistance;
      final td = t.time.difference(pts[prevIdx].time);
      if (i == 0 || (d >= 100 || td.inSeconds >= 30 || i == pts.length - 1)) {
        if (zoom < 12 && i != pts.length - 1) {
          prevIdx = i;
          continue;
        }
        final pt = t.point;
        if (prevLabelPoint != null &&
            _screenDistance(prevLabelPoint, pt) < 80 &&
            i != pts.length - 1) {
          prevIdx = i;
          continue;
        }
        final dur = fmtTime(t.time);
        final dist = fmtDistance(t.totalDistance);
        labels.add(
          Marker(
            point: pt,
            width: 120,
            height: 16,
            child: strokeText(
              '$dur  $dist',
              fill: Colors.purpleAccent,
              fontSize: 10,
            ),
          ),
        );
        prevIdx = i;
        prevLabelPoint = t.point;
      }
    }
    return labels;
  }

  void _showSavedTracksSheet() {
    showNaviSheet(
      context,
      title: '我的轨迹',
      subtitle: _trackStorage.savedRecordings.isEmpty
          ? null
          : '${_trackStorage.savedRecordings.length} 条本地记录 · 点击载入地图',
      child: StatefulBuilder(
        builder: (sheetCtx, setSheet) {
          final recs = _trackStorage.savedRecordings;
          if (recs.isEmpty) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Column(
                children: [
                  const Icon(
                    Icons.route_rounded,
                    size: 40,
                    color: NaviColors.textFaint,
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    '还没有保存的轨迹',
                    style: TextStyle(fontSize: 13, color: NaviColors.textDim),
                  ),
                  const SizedBox(height: 5),
                  const Text(
                    '开始记录后，轨迹会自动保存在本机',
                    style: TextStyle(fontSize: 11, color: NaviColors.textFaint),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: NaviColors.danger,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 40),
                    ),
                    onPressed: () {
                      Navigator.of(sheetCtx).pop();
                      _startRecording();
                    },
                    icon: const Icon(
                      Icons.fiber_manual_record_rounded,
                      size: 16,
                    ),
                    label: const Text('开始记录'),
                  ),
                ],
              ),
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final rec in recs)
                _TrackListTile(
                  rec: rec,
                  loaded: _loadedTrackName == rec.name,
                  onTap: () {
                    if (_loadedTrackName == rec.name) {
                      setState(() {
                        _loadedTrack = null;
                        _loadedTrackName = null;
                      });
                      setSheet(() {});
                      return;
                    }
                    Navigator.of(sheetCtx).pop();
                    _loadRecording(rec);
                  },
                  onDelete: () async {
                    await _deleteRecording(rec);
                    setSheet(() {});
                    if (mounted) setState(() {});
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  String _sourceDescription(int index) {
    switch (index) {
      case 0:
        return 'Esri World Imagery · 全球覆盖';
      case 1:
        return 'Esri Clarity · 高清影像';
      case 2:
        return '国内卫星影像 · 已校正 GCJ-02 偏移';
      default:
        return '';
    }
  }

  void _showLayersSheet() {
    showNaviSheet(
      context,
      title: '地图图层',
      subtitle: '卫星影像源 · 当前 ${tileSources[_tileSourceIndex].$1}',
      child: StatefulBuilder(
        builder: (sheetCtx, setSheet) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (int i = 0; i < tileSources.length; i++)
                _SourceOption(
                  name: tileSources[i].$1,
                  description: _sourceDescription(i),
                  selected: _tileSourceIndex == i,
                  onTap: () async {
                    Navigator.of(sheetCtx).pop();
                    await _switchTileSource(i);
                  },
                ),
              const SizedBox(height: 14),
              Container(height: 1, color: NaviColors.divider),
              const SizedBox(height: 14),
              Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: NaviColors.primarySoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.offline_pin_rounded,
                      size: 19,
                      color: NaviColors.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '离线地图',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          '缓存当前视野及邻近缩放级别，无网络时仍可浏览',
                          style: TextStyle(
                            fontSize: 11,
                            color: NaviColors.textDim,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 44,
                child: FilledButton.icon(
                  onPressed: _downloading
                      ? null
                      : () {
                          Navigator.of(sheetCtx).pop();
                          _startDownload();
                        },
                  icon: Icon(
                    _downloading
                        ? Icons.hourglass_top_rounded
                        : Icons.download_rounded,
                    size: 18,
                  ),
                  label: Text(_downloading ? '已有下载任务进行中' : '下载当前视野'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _toggleOrientation() {
    final landscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    SystemChrome.setPreferredOrientations(
      landscape
          ? [DeviceOrientation.portraitUp]
          : [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
    );
  }

  void _showToolsSheet() {
    showNaviSheet(
      context,
      title: '工具',
      subtitle: '地图显示、离线缓存与记录辅助',
      child: StatefulBuilder(
        builder: (sheetCtx, setSheet) {
          void apply(VoidCallback change, {bool closeAfter = false}) {
            setState(change);
            if (closeAfter) {
              Navigator.of(sheetCtx).pop();
            } else {
              setSheet(() {});
            }
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GridView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 6,
                  mainAxisExtent: 88,
                ),
                children: [
                  _ToolItem(
                    icon: Icons.grid_on_rounded,
                    label: '图廓网格',
                    active: _cartographicMode,
                    onTap: () => apply(() {
                      _cartographicMode = !_cartographicMode;
                      if (_cartographicMode &&
                          _gridOrigin == null &&
                          _located) {
                        _gridOrigin = _center;
                      }
                    }),
                  ),
                  _ToolItem(
                    icon: Icons.pin_drop_outlined,
                    label: '坐标标注',
                    active: _showCoordinates,
                    onTap: () =>
                        apply(() => _showCoordinates = !_showCoordinates),
                  ),
                  _ToolItem(
                    icon: Icons.screen_rotation_rounded,
                    label: '屏幕方向',
                    onTap: _toggleOrientation,
                  ),
                  _ToolItem(
                    icon: Icons.folder_open_rounded,
                    label: '已存轨迹',
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      _showSavedTracksSheet();
                    },
                  ),
                  _ToolItem(
                    icon: Icons.download_rounded,
                    label: _downloading ? '取消下载' : '离线下载',
                    active: _downloading,
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      if (_downloading) {
                        _cancelDownload();
                      } else {
                        _startDownload();
                      }
                    },
                  ),
                  _ToolItem(
                    icon: Icons.map_outlined,
                    label: '地图图层',
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      _showLayersSheet();
                    },
                  ),
                  _ToolItem(
                    icon: Icons.terminal_rounded,
                    label: '诊断日志',
                    active: _showLogs,
                    onTap: () =>
                        apply(() => _showLogs = !_showLogs, closeAfter: true),
                  ),
                  _ToolItem(
                    icon: Icons.navigation_rounded,
                    label: '模拟轨迹',
                    active: _debugSim,
                    onTap: () => apply(_toggleDebugSim),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(height: 1, color: NaviColors.divider),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(
                    Icons.info_outline_rounded,
                    size: 15,
                    color: NaviColors.textFaint,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '影像数据来自 ${tileSources[_tileSourceIndex].$1}，离线缓存保存在本机。',
                      style: const TextStyle(
                        fontSize: 11,
                        color: NaviColors.textFaint,
                      ),
                    ),
                  ),
                ],
              ),
              if (_savedWaypoints.isNotEmpty) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: NaviColors.danger,
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 36),
                    ),
                    onPressed: () => apply(() {
                      _savedWaypoints.clear();
                      _editingSavedSetIndex = -1;
                      _editingSavedIndex = -1;
                    }),
                    icon: const Icon(Icons.layers_clear_rounded, size: 16),
                    label: Text('清除 ${_savedWaypoints.length} 组已保存标点'),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildLogPanel() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: GlassPanel(
            padding: EdgeInsets.zero,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 4, 0),
                    child: Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                            color: NaviColors.success,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          '诊断日志',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${_logs.length}',
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: NaviColors.textFaint,
                          ),
                        ),
                        IconButton(
                          tooltip: '清空',
                          icon: const Icon(
                            Icons.delete_sweep_rounded,
                            size: 18,
                          ),
                          onPressed: () => setState(_logs.clear),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () => setState(() => _showLogs = false),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                      itemCount: _logs.length,
                      itemBuilder: (_, i) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1),
                        child: Text(
                          _logs[i],
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: _logs[i].contains('error')
                                ? NaviColors.danger
                                : NaviColors.textDim,
                            fontSize: 10.5,
                            height: 1.35,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCrosshair() {
    return IgnorePointer(
      child: Center(
        child: CustomPaint(
          size: const Size(40, 40),
          painter: CrosshairPainter(
            color: _measuring
                ? NaviColors.warn
                : (_waypointMode ? NaviColors.primary : Colors.white),
          ),
        ),
      ),
    );
  }

  Widget _buildCrosshairLabels() {
    final center = _mapController.camera.center;
    final labels = <Widget>[];
    if (_showCoordinates) {
      final lat = toDms(center.latitude, isLat: true, decimals: 2);
      final lng = toDms(center.longitude, isLat: false, decimals: 2);
      labels.add(strokeText('$lat  $lng', fill: Colors.white, fontSize: 10));
    }
    if (_waypointMode && _waypoints.isNotEmpty) {
      final dist = _distanceCalc.as(
        LengthUnit.Meter,
        _waypoints.last.point,
        center,
      );
      labels.add(
        strokeText(fmtDistance(dist), fill: Colors.white70, fontSize: 10),
      );
    }
    if (labels.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: labels),
      ),
    );
  }

  void _eraseMeasurement(LatLng tap) {
    double bestDist = double.infinity;
    int bestIdx = -1;
    for (int i = 0; i < _measurements.length; i++) {
      final m = _measurements[i];
      final dist = _distToSegment(tap, m.from, m.to);
      if (dist < bestDist) {
        bestDist = dist;
        bestIdx = i;
      }
    }
    final mPerPixel =
        156543.0 *
        math.cos(tap.latitude * math.pi / 180) /
        math.pow(2.0, _mapController.camera.zoom);
    if (bestDist < 30 * mPerPixel && bestIdx >= 0) {
      setState(() => _measurements.removeAt(bestIdx));
    }
  }

  double _distToSegment(LatLng p, LatLng a, LatLng b) {
    final px = p.longitude;
    final py = p.latitude;
    final ax = a.longitude;
    final ay = a.latitude;
    final bx = b.longitude;
    final by = b.latitude;
    final abx = bx - ax;
    final aby = by - ay;
    final apx = px - ax;
    final apy = py - ay;
    final t = ((apx * abx + apy * aby) / (abx * abx + aby * aby)).clamp(
      0.0,
      1.0,
    );
    final cx = ax + t * abx;
    final cy = ay + t * aby;
    final dx = px - cx;
    final dy = py - cy;
    final distDeg = math.sqrt(dx * dx + dy * dy);
    return distDeg * 111320.0;
  }

  Widget _buildDrawArrowPolyline() {
    final center = _mapController.camera.center;
    return PolylineLayer(
      polylines: _arrowPolylines(_measureStart!, center, Colors.yellow),
    );
  }

  List<Marker> _buildDrawArrowLabels() {
    final center = _mapController.camera.center;
    return _arrowLabel(_measureStart!, center, Colors.yellow);
  }

  Widget _buildMeasurementPolyline() {
    final lines = <Polyline>[];
    for (final m in _measurements) {
      lines.addAll(_arrowPolylines(m.from, m.to, Colors.yellowAccent));
    }
    return PolylineLayer(polylines: lines);
  }

  List<Marker> _buildMeasurementLabels() {
    final markers = <Marker>[];
    for (final m in _measurements) {
      markers.addAll(_arrowLabel(m.from, m.to, Colors.yellowAccent));
    }
    return markers;
  }

  List<Polyline> _arrowPolylines(LatLng from, LatLng to, Color color) {
    return [
      Polyline(points: [from, to], color: color, strokeWidth: 2.5),
    ];
  }

  List<Marker> _arrowLabel(LatLng from, LatLng to, Color color) {
    final dist = _distanceCalc.as(LengthUnit.Meter, from, to);
    final bearing = _distanceCalc.bearing(from, to);
    final az = (bearing + 360) % 360;
    final direction = bearingToCardinal(az);
    final angleRad = bearing * math.pi / 180;
    final cosLat = math.cos(to.latitude * math.pi / 180);
    final mPerPixel =
        156543.0 * cosLat / math.pow(2.0, _mapController.camera.zoom);
    final backM = 40.0 * mPerPixel;
    final perpM = 20.0 * mPerPixel;

    var textRot = angleRad - math.pi / 2;
    if (az > 180) {
      textRot += math.pi;
    }
    final backLng = -math.sin(angleRad) * backM / (111320.0 * cosLat);
    final backLat = -math.cos(angleRad) * backM / 111320.0;
    var perpLng = math.cos(angleRad) * perpM / (111320.0 * cosLat);
    var perpLat = -math.sin(angleRad) * perpM / 111320.0;
    if (perpLat < 0) {
      perpLng = -perpLng;
      perpLat = -perpLat;
    }
    final labelLng = to.longitude + backLng + perpLng;
    final labelLat = to.latitude + backLat + perpLat;

    return [
      Marker(
        point: to,
        width: 18,
        height: 20,
        child: Transform.rotate(
          angle: angleRad,
          child: CustomPaint(
            size: const Size(18, 20),
            painter: ArrowHeadPainter(color),
          ),
        ),
      ),
      Marker(
        point: LatLng(labelLat, labelLng),
        width: 120,
        height: 16,
        child: Transform.rotate(
          angle: textRot,
          child: strokeText(
            '${fmtDistance(dist)}  ${az.toStringAsFixed(1)}°$direction',
            fill: color,
            fontSize: 10,
            minWidth: 120,
          ),
        ),
      ),
    ];
  }

  double _waypointTotalDistance() {
    double d = 0;
    for (int i = 1; i < _waypoints.length; i++) {
      d += _distanceCalc.as(
        LengthUnit.Meter,
        _waypoints[i - 1].point,
        _waypoints[i].point,
      );
    }
    return d;
  }

  double _screenDistance(LatLng a, LatLng b) {
    try {
      final camera = _mapController.camera;
      final p1 = camera.latLngToScreenOffset(a);
      final p2 = camera.latLngToScreenOffset(b);
      final dx = p1.dx - p2.dx;
      final dy = p1.dy - p2.dy;
      return math.sqrt(dx * dx + dy * dy);
    } catch (_) {
      return double.infinity;
    }
  }

  Widget _buildWaypointLines() {
    final lines = <Polyline>[];
    for (int i = 1; i < _waypoints.length; i++) {
      lines.add(
        Polyline(
          points: [_waypoints[i - 1].point, _waypoints[i].point],
          color: i.isOdd ? Colors.orange : Colors.deepOrange,
          strokeWidth: 3,
          pattern: StrokePattern.dotted(),
        ),
      );
    }
    return PolylineLayer(polylines: lines);
  }

  Widget _buildWaypointPreview() {
    final center = _mapController.camera.center;
    final i = _waypoints.length;
    return PolylineLayer(
      polylines: [
        Polyline(
          points: [_waypoints.last.point, center],
          color: i.isOdd ? Colors.orange : Colors.deepOrange,
          strokeWidth: 3,
          pattern: StrokePattern.dotted(),
        ),
      ],
    );
  }

  Widget _buildWaypointLayer() {
    final markers = <Marker>[];
    double cum = 0;
    LatLng? prevShown;
    for (int i = 0; i < _waypoints.length; i++) {
      final wp = _waypoints[i];
      final p = wp.point;
      if (i > 0) {
        cum += _distanceCalc.as(LengthUnit.Meter, _waypoints[i - 1].point, p);
      }
      if (prevShown != null &&
          _screenDistance(prevShown, p) < 28 &&
          i != _waypoints.length - 1) {
        continue;
      }
      prevShown = p;
      final lat = toDms(p.latitude, isLat: true);
      final lng = toDms(p.longitude, isLat: false);
      final color = i == 0 ? Colors.green : Colors.orange;
      final name = wp.name;
      markers.add(
        Marker(
          point: p,
          width: 200,
          height: 24,
          child: GestureDetector(
            onTap: () => setState(() => _editingWaypointIndex = i),
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.topCenter,
              children: [
                if (name.isNotEmpty)
                  Positioned(
                    top: -16,
                    left: 0,
                    right: 0,
                    child: strokeText(name, fill: Colors.white, fontSize: 12),
                  ),
                Container(
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: const [
                      BoxShadow(color: Colors.black26, blurRadius: 3),
                    ],
                  ),
                  width: 24,
                  height: 24,
                  child: Center(
                    child: Text(
                      '${i + 1}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 28,
                  left: 0,
                  right: 0,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_showCoordinates) ...[
                        strokeText(lat, fill: color, fontSize: 9),
                        strokeText(lng, fill: color, fontSize: 9),
                      ],
                      strokeText(
                        fmtDistance(cum),
                        fill: Colors.white70,
                        fontSize: 9,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return MarkerLayer(markers: markers);
  }

  List<Marker> _buildWaypointLabels() {
    final labels = <Marker>[];
    for (int i = 1; i < _waypoints.length; i++) {
      final p1 = _waypoints[i - 1].point;
      final p2 = _waypoints[i].point;

      if (_screenDistance(p1, p2) < 60) continue;

      final dist = _distanceCalc.as(LengthUnit.Meter, p1, p2);
      final bearing = _distanceCalc.bearing(p1, p2);
      final az = (bearing + 360) % 360;
      final direction = bearingToCardinal(az);

      final mid = LatLng(
        (p1.latitude + p2.latitude) / 2,
        (p1.longitude + p2.longitude) / 2,
      );

      labels.add(
        Marker(
          point: mid,
          width: 120,
          height: 16,
          child: strokeText(
            '${fmtDistance(dist)}  ${az.toStringAsFixed(1)}°${direction.isNotEmpty ? " $direction" : ""}',
          ),
        ),
      );
    }
    return labels;
  }

  Widget _buildSavedWaypointLines(int si) {
    final pts = _savedWaypoints[si];
    final lines = <Polyline>[];
    for (int i = 1; i < pts.length; i++) {
      lines.add(
        Polyline(
          points: [pts[i - 1].point, pts[i].point],
          color: Colors.tealAccent,
          strokeWidth: 3,
          pattern: StrokePattern.dotted(),
        ),
      );
    }
    return PolylineLayer(polylines: lines);
  }

  Widget _buildSavedWaypointLayer(int si) {
    final pts = _savedWaypoints[si];
    final markers = <Marker>[];
    double cum = 0;
    LatLng? prevShown;
    for (int i = 0; i < pts.length; i++) {
      final wp = pts[i];
      final p = wp.point;
      if (i > 0) cum += _distanceCalc.as(LengthUnit.Meter, pts[i - 1].point, p);
      if (prevShown != null &&
          _screenDistance(prevShown, p) < 28 &&
          i != pts.length - 1) {
        continue;
      }
      prevShown = p;
      final lat = toDms(p.latitude, isLat: true);
      final lng = toDms(p.longitude, isLat: false);
      markers.add(
        Marker(
          point: p,
          width: 200,
          height: 24,
          child: GestureDetector(
            onTap: () => setState(() {
              _editingSavedSetIndex = si;
              _editingSavedIndex = i;
            }),
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.topCenter,
              children: [
                if (wp.name.isNotEmpty)
                  Positioned(
                    top: -16,
                    left: 0,
                    right: 0,
                    child: strokeText(
                      wp.name,
                      fill: Colors.white,
                      fontSize: 12,
                    ),
                  ),
                Container(
                  decoration: BoxDecoration(
                    color: Colors.teal,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: const [
                      BoxShadow(color: Colors.black26, blurRadius: 3),
                    ],
                  ),
                  width: 24,
                  height: 24,
                  child: Center(
                    child: Text(
                      '${i + 1}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 28,
                  left: 0,
                  right: 0,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_showCoordinates) ...[
                        strokeText(lat, fill: Colors.teal, fontSize: 9),
                        strokeText(lng, fill: Colors.teal, fontSize: 9),
                      ],
                      strokeText(
                        fmtDistance(cum),
                        fill: Colors.white70,
                        fontSize: 9,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return MarkerLayer(markers: markers);
  }

  List<Marker> _buildSavedWaypointLabels(int si) {
    final pts = _savedWaypoints[si];
    final labels = <Marker>[];
    for (int i = 1; i < pts.length; i++) {
      final p1 = pts[i - 1].point;
      final p2 = pts[i].point;

      if (_screenDistance(p1, p2) < 60) continue;

      final dist = _distanceCalc.as(LengthUnit.Meter, p1, p2);
      final bearing = _distanceCalc.bearing(p1, p2);
      final az = (bearing + 360) % 360;
      final direction = bearingToCardinal(az);
      final mid = LatLng(
        (p1.latitude + p2.latitude) / 2,
        (p1.longitude + p2.longitude) / 2,
      );
      labels.add(
        Marker(
          point: mid,
          width: 120,
          height: 16,
          child: strokeText(
            '${fmtDistance(dist)}  ${az.toStringAsFixed(1)}°${direction.isNotEmpty ? " $direction" : ""}',
          ),
        ),
      );
    }
    return labels;
  }

  Widget _buildLocationMarker() {
    final lat = toDms(_center.latitude, isLat: true);
    final lng = toDms(_center.longitude, isLat: false);
    final hasHeading = _heading >= 0;
    final headingRad = _heading * math.pi / 180;
    const triDist = 18.0;
    final triDx = triDist * math.sin(headingRad);
    final triDy = -triDist * math.cos(headingRad);

    return MarkerLayer(
      markers: [
        Marker(
          point: _center,
          width: 240,
          height: 110,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Center(
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: NaviColors.primary.withValues(alpha: 0.16),
                    border: Border.all(
                      color: NaviColors.primary.withValues(alpha: 0.35),
                    ),
                  ),
                ),
              ),
              Center(
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x66000000),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Center(
                    child: Container(
                      width: 16,
                      height: 16,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: NaviColors.primary,
                      ),
                    ),
                  ),
                ),
              ),
              if (hasHeading)
                Positioned(
                  left: 120 + triDx - 6,
                  top: 55 + triDy - 9,
                  child: Transform.rotate(
                    angle: headingRad,
                    child: CustomPaint(
                      size: const Size(12, 16),
                      painter: HeadingTrianglePainter(),
                    ),
                  ),
                ),
              if (_showCoordinates)
                Positioned(
                  top: 82,
                  left: 0,
                  right: 0,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      strokeText(lat, fill: NaviColors.primary, fontSize: 11),
                      strokeText(lng, fill: NaviColors.primary, fontSize: 11),
                    ],
                  ),
                ),
              if (hasHeading)
                Positioned(
                  top: 2,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: strokeText(
                      '${_heading.toStringAsFixed(0).padLeft(3, '0')} ${bearingToCardinal(_heading)}',
                      fill: NaviColors.primary,
                      fontSize: 10,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _BottomNavItem extends StatelessWidget {
  const _BottomNavItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
    this.labelColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;
  final Color? labelColor;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? NaviColors.text;
    return Expanded(
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 22, color: tint),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    color: labelColor ?? color ?? NaviColors.textDim,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackListTile extends StatelessWidget {
  const _TrackListTile({
    required this.rec,
    required this.loaded,
    required this.onTap,
    required this.onDelete,
  });

  final SavedRecording rec;
  final bool loaded;
  final VoidCallback onTap;
  final Future<void> Function() onDelete;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: NaviColors.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: loaded
              ? NaviColors.primary.withValues(alpha: 0.5)
              : NaviColors.divider,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: NaviColors.loadSoft,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    loaded ? Icons.check_circle_rounded : Icons.route_rounded,
                    size: 19,
                    color: NaviColors.load,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        rec.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${rec.pointCount} 个点 · ${fmtDistance(rec.totalDistance)}'
                        '${loaded ? ' · 已显示在地图' : ''}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: NaviColors.textDim,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '删除',
                  icon: const Icon(Icons.delete_outline_rounded, size: 19),
                  onPressed: () => onDelete(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SourceOption extends StatelessWidget {
  const _SourceOption({
    required this.name,
    required this.description,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final String description;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: NaviColors.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: selected
              ? NaviColors.primary.withValues(alpha: 0.6)
              : NaviColors.divider,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: selected
                        ? NaviColors.primarySoft
                        : NaviColors.divider,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    Icons.satellite_alt_rounded,
                    size: 19,
                    color: selected ? NaviColors.primary : NaviColors.textDim,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        description,
                        style: const TextStyle(
                          fontSize: 11,
                          color: NaviColors.textDim,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 20,
                  color: selected ? NaviColors.primary : NaviColors.textFaint,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolItem extends StatelessWidget {
  const _ToolItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 46,
              height: 46,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Container(
                      decoration: BoxDecoration(
                        color: active
                            ? NaviColors.primarySoft
                            : NaviColors.surfaceAlt,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: active
                              ? NaviColors.primary.withValues(alpha: 0.5)
                              : NaviColors.divider,
                        ),
                      ),
                      child: Icon(
                        icon,
                        size: 21,
                        color: active ? NaviColors.primary : NaviColors.text,
                      ),
                    ),
                  ),
                  if (active)
                    Positioned(
                      top: 3,
                      right: 3,
                      child: Container(
                        width: 13,
                        height: 13,
                        decoration: BoxDecoration(
                          color: NaviColors.primary,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: NaviColors.surface,
                            width: 1.5,
                          ),
                        ),
                        child: const Icon(
                          Icons.check_rounded,
                          size: 8,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 7),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                color: active ? NaviColors.text : NaviColors.textDim,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
