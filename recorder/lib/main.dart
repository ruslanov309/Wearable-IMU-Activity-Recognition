import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

const String bmi160ServiceUuid = '7b8f0001-2c6a-4d4c-9f0a-5f6a9c0b1600';
const String bmi160DataCharacteristicUuid =
    '7b8f0002-2c6a-4d4c-9f0a-5f6a9c0b1600';
const String handDeviceName = 'BMIH';
const String legDeviceName = 'BMIL';
const MethodChannel filesChannel = MethodChannel('bmi160_recorder/files');

void main() {
  runApp(const BmiRecorderApp());
}

class BmiRecorderApp extends StatelessWidget {
  const BmiRecorderApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'BMI160 Recorder',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0E7C7B)),
        useMaterial3: true,
      ),
      home: const RecorderPage(),
    );
  }
}

class RecorderPage extends StatefulWidget {
  const RecorderPage({super.key});

  @override
  State<RecorderPage> createState() => _RecorderPageState();
}

class _RecorderPageState extends State<RecorderPage> {
  final Map<String, ScanResult> _devices = {};
  final List<_SensorSession> _sessions = [];

  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<BluetoothAdapterState>? _adapterSubscription;

  String? _handDeviceId;
  String? _legDeviceId;
  bool _isScanning = false;
  bool _isPreparing = false;
  bool _isRecording = false;
  int _countdown = 0;
  DateTime? _recordingStartedAt;
  String _status = 'Requesting permissions...';
  String? _lastSavePath;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _scanSubscription?.cancel();
    _adapterSubscription?.cancel();
    _closeSessions();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final granted = await _requestPermissions();
    if (!mounted) return;

    if (!granted) {
      setState(() => _status = 'Bluetooth and location permissions are required.');
      return;
    }

    _adapterSubscription = FlutterBluePlus.adapterState.listen((state) {
      if (!mounted) return;
      if (state == BluetoothAdapterState.on) {
        setState(() => _status = 'Bluetooth is on. Scanning...');
        _startScan();
      } else {
        setState(() => _status = 'Turn on Bluetooth on your phone.');
      }
    });

    final state = await FlutterBluePlus.adapterState.first;
    if (state == BluetoothAdapterState.on) {
      await _startScan();
    } else {
      setState(() => _status = 'Turn on Bluetooth on your phone.');
    }
  }

  Future<bool> _requestPermissions() async {
    final results = await <Permission>[
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.bluetooth,
      Permission.locationWhenInUse,
    ].request();

    return results.values.every(
      (status) => status.isGranted || status.isLimited,
    );
  }

  Future<void> _startScan() async {
    if (_isRecording || _isPreparing) return;

    await _scanSubscription?.cancel();
    await FlutterBluePlus.stopScan();
    _forgetDisconnectedSensor('hand');
    _forgetDisconnectedSensor('leg');

    _scanSubscription = FlutterBluePlus.scanResults.listen((results) {
      var changed = false;
      for (final result in results) {
        final sourceCode = _sourceCodeForResult(result);
        if (sourceCode == null) continue;

        final id = result.device.remoteId.str;
        _devices[id] = result;
        if (sourceCode == 'hand' && !_isSourceConnected('hand')) {
          _handDeviceId = id;
        }
        if (sourceCode == 'leg' && !_isSourceConnected('leg')) {
          _legDeviceId = id;
        }
        changed = true;
      }
      if (changed && mounted) setState(() {});
    });

    setState(() {
      _isScanning = true;
      _status = 'Looking for the wrist and leg sensors...';
    });

    try {
      await FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 12),
        androidUsesFineLocation: true,
      );
      if (mounted) {
        setState(() {
          final found = [
            if (_handDeviceId != null) 'wrist',
            if (_legDeviceId != null) 'leg',
          ].join(', ');
          _status = found.isEmpty
              ? 'No compatible sensors found.'
              : 'Sensors found: $found';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Scan failed: $error');
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
  }

  bool get _hasConnectedSensors => _sessions.isNotEmpty;

  bool _isSourceConnected(String sourceCode) =>
      _sessions.any((session) => session.sourceCode == sourceCode);

  String _otherSource(String sourceCode) =>
      sourceCode == 'hand' ? 'leg' : 'hand';

  String _sourceTitle(String sourceCode) =>
      sourceCode == 'hand' ? 'Wrist' : 'Leg';

  void _forgetDisconnectedSensor(String sourceCode) {
    if (_isSourceConnected(sourceCode)) return;
    final id = sourceCode == 'hand' ? _handDeviceId : _legDeviceId;
    if (id != null) _devices.remove(id);
    if (sourceCode == 'hand') _handDeviceId = null;
    if (sourceCode == 'leg') _legDeviceId = null;
  }

  _SensorSession? _sessionForSource(String sourceCode) {
    for (final session in _sessions) {
      if (session.sourceCode == sourceCode) return session;
    }
    return null;
  }

  ScanResult? _resultForSource(String sourceCode) {
    final id = sourceCode == 'hand' ? _handDeviceId : _legDeviceId;
    if (id == null) return null;
    return _devices[id];
  }

  Future<void> _connectSource(String sourceCode) async {
    if (_isRecording || _isPreparing) return;
    if (_isSourceConnected(sourceCode)) return;

    final result = _resultForSource(sourceCode);
    if (result == null) {
      _showMessage(
        sourceCode == 'hand'
            ? 'Wrist sensor not found.'
            : 'Leg sensor not found.',
      );
      return;
    }

    final title = _sourceTitle(sourceCode);

    setState(() {
      _isPreparing = true;
      _status = 'Connecting to $title...';
      _lastSavePath = null;
    });

    try {
      await FlutterBluePlus.stopScan();
      await Future.delayed(const Duration(milliseconds: 500));
      _sessions.add(
        await _connectSensor(_SelectedSensor(sourceCode, title, result)),
      );

      if (!mounted) return;
      setState(() {
        _isPreparing = false;
        final other = _sourceTitle(_otherSource(sourceCode)).toLowerCase();
        _status = _isSourceConnected(_otherSource(sourceCode))
            ? 'Both sensors are connected.'
            : '$title connected. You can also connect the $other sensor.';
      });

      if (!_isSourceConnected(_otherSource(sourceCode))) {
        await _startScan();
      }
    } catch (error) {
      await _disconnectSource(sourceCode, silent: true);
      if (!mounted) return;
      setState(() {
        _isPreparing = false;
        _status = 'Could not connect to $title: $error';
      });
    }
  }

  Future<void> _disconnectSource(
    String sourceCode, {
    bool silent = false,
  }) async {
    if (_isRecording || _isPreparing) return;
    final session = _sessionForSource(sourceCode);
    if (session != null) {
      await session.subscription?.cancel();
      if (session.device.isConnected) await session.device.disconnect();
      _sessions.remove(session);
    }
    if (silent || !mounted) return;
    final title = _sourceTitle(sourceCode);
    setState(() => _status = 'Disconnected: $title');
    await _startScan();
  }

  Future<void> _disconnectSensors() async {
    if (_isRecording || _isPreparing) return;
    await _closeSessions();
    if (!mounted) return;
    setState(() => _status = 'Sensors disconnected.');
    await _startScan();
  }

  Future<void> _startRecording() async {
    if (_isRecording || _isPreparing) return;
    if (!_hasConnectedSensors) {
      _showMessage(
        'Connect the wrist sensor, the leg sensor, or both to start recording.',
      );
      return;
    }

    setState(() {
      _isPreparing = true;
      _status = 'Preparing to record...';
      _lastSavePath = null;
    });

    try {
      for (final session in _sessions) {
        session.resetSamples();
      }

      for (var value = 3; value > 0; value--) {
        if (!mounted) return;
        setState(() {
          _countdown = value;
          _status = 'Recording starts in $value...';
        });
        await Future.delayed(const Duration(seconds: 1));
      }

      if (!mounted) return;
      setState(() {
        _countdown = 0;
        _isPreparing = false;
        _isRecording = true;
        _recordingStartedAt = DateTime.now();
        _status = 'Recording';
      });
      await _setRecordingNotifications(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isPreparing = false;
        _countdown = 0;
        _status = 'Could not start recording: $error';
      });
    }
  }

  Future<_SensorSession> _connectSensor(_SelectedSensor sensor) async {
    final device = sensor.result.device;
    if (device.isConnected) {
      await device.disconnect();
      await Future.delayed(const Duration(milliseconds: 500));
    }

    await device.connect(
      license: License.nonprofit,
      timeout: const Duration(seconds: 25),
      mtu: null,
    );
    await _prepareFastBleConnection(device);

    final services = await device.discoverServices();
    BluetoothCharacteristic? characteristic;
    for (final service in services) {
      if (service.uuid.str.toLowerCase() != bmi160ServiceUuid) continue;

      for (final item in service.characteristics) {
        if (item.uuid.str.toLowerCase() == bmi160DataCharacteristicUuid &&
            (item.properties.notify || item.properties.indicate)) {
          characteristic = item;
          break;
        }
      }
      if (characteristic != null) break;
    }

    if (characteristic == null) {
      await device.disconnect();
      throw Exception(
        'The ${sensor.title} sensor has no BMI160 notification characteristic. Check the firmware.',
      );
    }

    final session = _SensorSession(
      sourceCode: sensor.sourceCode,
      sourceTitle: sensor.title,
      device: device,
      deviceName: _deviceName(sensor.result),
      serviceUuid: characteristic.serviceUuid.str,
      characteristicUuid: characteristic.uuid.str,
      characteristic: characteristic,
    );

    session.subscription = characteristic.onValueReceived.listen((payload) {
      if (!_isRecording || _recordingStartedAt == null) return;
      if (payload.isEmpty) return;

      final now = DateTime.now();
      session.addSample(
        payload,
        now,
        now.difference(_recordingStartedAt!).inMilliseconds,
      );
      if (mounted && session.sampleCount % 20 == 0) setState(() {});
    });

    if (characteristic.isNotifying) {
      await characteristic.setNotifyValue(false);
    }
    return session;
  }

  Future<void> _prepareFastBleConnection(BluetoothDevice device) async {
    if (!Platform.isAndroid) return;
    try {
      await device.requestConnectionPriority(
        connectionPriorityRequest: ConnectionPriority.high,
      );
    } catch (_) {
      // Recording continues if the phone declines a connection priority change.
    }
    try {
      await device.requestMtu(185, predelay: 0, timeout: 5);
    } catch (_) {
      // The standard BLE MTU accommodates a 20-byte payload.
    }
  }

  Future<void> _setSessionNotify(_SensorSession session, bool enabled) async {
    if (!session.device.isConnected) return;
    if (session.characteristic.isNotifying == enabled) return;
    try {
      await session.characteristic
          .setNotifyValue(enabled)
          .timeout(const Duration(milliseconds: 700));
    } catch (_) {
      // A notification toggle failure here leaves the next attempt available.
    }
  }

  Future<void> _setRecordingNotifications(bool enabled) async {
    final sessions = List<_SensorSession>.from(_sessions);
    for (final session in sessions) {
      await _setSessionNotify(session, enabled);
    }
  }

  Future<void> _stopRecording({bool disconnectOnly = false}) async {
    if (!_isRecording && !_isPreparing && !disconnectOnly) return;

    if (mounted) {
      setState(() {
        _isRecording = false;
        _isPreparing = false;
        _status = disconnectOnly ? _status : 'Saving CSV files...';
      });
    }

    final sessions = List<_SensorSession>.from(_sessions);
    final startedAt = _recordingStartedAt ?? DateTime.now();
    _recordingStartedAt = null;
    await _setRecordingNotifications(false);

    if (disconnectOnly) {
      await _closeSessions();
      return;
    }

    try {
      if (sessions.isEmpty) {
        if (!mounted) return;
        setState(() {
          _status = 'Connect a sensor to save a recording.';
        });
        return;
      }

      final paths = <String>[];
      for (final session in sessions) {
        paths.add(await _saveSession(session, startedAt));
      }
      if (!mounted) return;
      setState(() {
        _lastSavePath = paths.join('\n');
        final withoutData = sessions
            .where((session) => session.rows.isEmpty)
            .length;
        _status = withoutData == 0
            ? 'CSV files saved: ${paths.length}'
            : 'CSV files saved: ${paths.length}, empty files: $withoutData';
      });
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not save CSV: $error');
    }
  }

  Future<void> _closeSessions() async {
    _isRecording = false;
    _recordingStartedAt = null;
    await _setRecordingNotifications(false);
    for (final session in _sessions) {
      await session.subscription?.cancel();
      if (session.device.isConnected) await session.device.disconnect();
    }
    _sessions.clear();
  }

  Future<String> _saveSession(
    _SensorSession session,
    DateTime startedAt,
  ) async {
    final stamp = DateFormat('yyyy-MM-dd_HH-mm-ss').format(startedAt);
    final safeName = session.deviceName.replaceAll(
      RegExp(r'[^a-zA-Z0-9_-]+'),
      '_',
    );
    final fileName = 'bmi160_${session.sourceCode}_${safeName}_$stamp.csv';

    final rows = <List<dynamic>>[
      [
        'timestamp_iso',
        'elapsed_ms',
        'source',
        'device_name',
        'device_id',
        'service_uuid',
        'characteristic_uuid',
        'packet_index',
        'device_sample_index',
        'device_sample_us',
        'raw_hex',
        'ax_raw',
        'ay_raw',
        'az_raw',
        'gx_raw',
        'gy_raw',
        'gz_raw',
      ],
      if (session.rows.isEmpty)
        [
          DateTime.now().toIso8601String(),
          0,
          session.csvSource,
          session.deviceName,
          session.device.remoteId.str,
          session.serviceUuid,
          session.characteristicUuid,
          0,
          null,
          null,
          'NO_DATA',
          null,
          null,
          null,
          null,
          null,
          null,
        ]
      else
        ...session.rows,
    ];

    final csvContent = Csv().encode(rows);

    if (Platform.isAndroid) {
      final savedPath = await filesChannel.invokeMethod<String>(
        'saveCsvToDocuments',
        {'fileName': fileName, 'content': csvContent},
      );
      return savedPath ?? 'Documents/BMI160Records/$fileName';
    }

    final baseDirectory = await getApplicationDocumentsDirectory();
    final directory = Directory(
      '${baseDirectory.path}${Platform.pathSeparator}BMI160Records',
    );
    if (!await directory.exists()) await directory.create(recursive: true);

    final file = File('${directory.path}${Platform.pathSeparator}$fileName');
    await file.writeAsString(csvContent, flush: true);
    return file.path;
  }

  String _deviceName(ScanResult result) {
    final advName = result.advertisementData.advName.trim();
    final platformName = result.device.platformName.trim();
    if (advName.isNotEmpty) return advName;
    if (platformName.isNotEmpty) return platformName;
    return 'Unnamed device';
  }

  String? _sourceCodeForResult(ScanResult result) {
    final name = _deviceName(result).toUpperCase();
    if (name == handDeviceName || name.contains('BMI160_HAND')) return 'hand';
    if (name == legDeviceName || name.contains('BMI160_LEG')) return 'leg';

    final marker = _manufacturerMarker(result);
    if (marker == 'BMIH') return 'hand';
    if (marker == 'BMIL') return 'leg';

    if (_hasBmi160Service(result)) {
      if (!_isSourceConnected('hand') && _handDeviceId == null) return 'hand';
      if (!_isSourceConnected('leg') && _legDeviceId == null) return 'leg';
    }

    return null;
  }

  bool _hasBmi160Service(ScanResult result) {
    return result.advertisementData.serviceUuids.any(
      (uuid) => uuid.str.toLowerCase() == bmi160ServiceUuid,
    );
  }

  String? _manufacturerMarker(ScanResult result) {
    for (final bytes in result.advertisementData.manufacturerData.values) {
      final text = String.fromCharCodes(
        bytes.where((byte) => byte >= 32 && byte <= 126),
      );
      if (text.contains('BMIH')) return 'BMIH';
      if (text.contains('BMIL')) return 'BMIL';
    }
    return null;
  }

  String _deviceLabel(ScanResult result) {
    final name = _deviceName(result);
    final id = result.device.remoteId.str;
    return '$name  |  $id  |  RSSI ${result.rssi}';
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final canStart = !_isPreparing && !_isRecording && _hasConnectedSensors;
    final handResult = _resultForSource('hand');
    final legResult = _resultForSource('leg');

    return Scaffold(
      appBar: AppBar(
        title: const Text('BMI160 Recorder'),
        actions: [
          IconButton(
            tooltip: 'Scan',
            onPressed: _isRecording || _isPreparing ? null : _startScan,
            icon: Icon(_isScanning ? Icons.bluetooth_searching : Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _StatusPanel(
              status: _status,
              countdown: _countdown,
              isRecording: _isRecording,
              sampleCount: _sessions.fold<int>(
                0,
                (sum, item) => sum + item.sampleCount,
              ),
            ),
            const SizedBox(height: 16),
            Text('Compatible sensors: $handDeviceName and $legDeviceName'),
            const SizedBox(height: 8),
            _SensorConnectionCard(
              title: 'Wrist sensor',
              result: handResult,
              label: handResult == null ? null : _deviceLabel(handResult),
              connected: _isSourceConnected('hand'),
              busy: _isPreparing || _isRecording,
              onConnect: () => _connectSource('hand'),
              onDisconnect: () => _disconnectSource('hand'),
            ),
            const SizedBox(height: 12),
            _SensorConnectionCard(
              title: 'Leg sensor',
              result: legResult,
              label: legResult == null ? null : _deviceLabel(legResult),
              connected: _isSourceConnected('leg'),
              busy: _isPreparing || _isRecording,
              onConnect: () => _connectSource('leg'),
              onDisconnect: () => _disconnectSource('leg'),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: canStart ? _startRecording : null,
              icon: const Icon(Icons.fiber_manual_record),
              label: const Text('Start recording'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _isRecording || _isPreparing
                  ? () => _stopRecording()
                  : null,
              icon: const Icon(Icons.stop),
              label: const Text('Stop and save CSV'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _hasConnectedSensors && !_isRecording && !_isPreparing
                  ? _disconnectSensors
                  : null,
              icon: const Icon(Icons.bluetooth_disabled),
              label: const Text('Disconnect sensors'),
            ),
            const SizedBox(height: 20),
            if (_sessions.isNotEmpty) ...[
              Text(
                'Active connections',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              for (final session in _sessions) _SessionTile(session: session),
            ],
            if (_lastSavePath != null) ...[
              const SizedBox(height: 16),
              Text(
                'Last saved recording',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              SelectableText(_lastSavePath!),
            ],
          ],
        ),
      ),
    );
  }
}

class _SelectedSensor {
  const _SelectedSensor(this.sourceCode, this.title, this.result);

  final String sourceCode;
  final String title;
  final ScanResult result;
}

class _SensorSession {
  _SensorSession({
    required this.sourceCode,
    required this.sourceTitle,
    required this.device,
    required this.deviceName,
    required this.serviceUuid,
    required this.characteristicUuid,
    required this.characteristic,
  });

  final String sourceCode;
  final String sourceTitle;

  // Preserve the source values used by earlier recorder exports.
  String get csvSource => sourceCode == 'hand' ? 'Рука' : 'Нога';
  final BluetoothDevice device;
  final String deviceName;
  final String serviceUuid;
  final String characteristicUuid;
  final BluetoothCharacteristic characteristic;
  final List<List<dynamic>> rows = [];
  StreamSubscription<List<int>>? subscription;
  int sampleCount = 0;

  void addSample(List<int> payload, DateTime timestamp, int elapsedMs) {
    sampleCount++;
    final parsed = _parseBmi160Payload(payload);
    rows.add([
      timestamp.toIso8601String(),
      elapsedMs,
      csvSource,
      deviceName,
      device.remoteId.str,
      serviceUuid,
      characteristicUuid,
      sampleCount,
      parsed?.sampleIndex,
      parsed?.sampleTimeUs,
      payload.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(' '),
      parsed?.ax,
      parsed?.ay,
      parsed?.az,
      parsed?.gx,
      parsed?.gy,
      parsed?.gz,
    ]);
  }

  void resetSamples() {
    rows.clear();
    sampleCount = 0;
  }

  static _ParsedBmi160Payload? _parseBmi160Payload(List<int> payload) {
    if (payload.length < 12) return null;
    final data = ByteData.sublistView(Uint8List.fromList(payload));
    final offset = payload.length >= 20 ? 8 : 0;
    return _ParsedBmi160Payload(
      sampleIndex: payload.length >= 20
          ? data.getUint32(0, Endian.little)
          : null,
      sampleTimeUs: payload.length >= 20
          ? data.getUint32(4, Endian.little)
          : null,
      ax: data.getInt16(offset, Endian.little),
      ay: data.getInt16(offset + 2, Endian.little),
      az: data.getInt16(offset + 4, Endian.little),
      gx: data.getInt16(offset + 6, Endian.little),
      gy: data.getInt16(offset + 8, Endian.little),
      gz: data.getInt16(offset + 10, Endian.little),
    );
  }
}

class _ParsedBmi160Payload {
  const _ParsedBmi160Payload({
    required this.sampleIndex,
    required this.sampleTimeUs,
    required this.ax,
    required this.ay,
    required this.az,
    required this.gx,
    required this.gy,
    required this.gz,
  });

  final int? sampleIndex;
  final int? sampleTimeUs;
  final int ax;
  final int ay;
  final int az;
  final int gx;
  final int gy;
  final int gz;
}

class _StatusPanel extends StatelessWidget {
  const _StatusPanel({
    required this.status,
    required this.countdown,
    required this.isRecording,
    required this.sampleCount,
  });

  final String status;
  final int countdown;
  final bool isRecording;
  final int sampleCount;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final recordingColor = const Color(0xFF1F9D55);
    final idleColor = scheme.primary;
    final stateText = countdown > 0
        ? '$countdown'
        : isRecording
        ? 'RECORDING'
        : 'Idle';
    final stateColor = isRecording ? recordingColor : idleColor;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            isRecording ? Icons.sensors : Icons.bluetooth,
            color: stateColor,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(status, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 4),
                Text('Packets recorded: $sampleCount'),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            constraints: const BoxConstraints(minWidth: 104),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              border: Border.all(color: stateColor, width: 1.4),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              stateText,
              textAlign: TextAlign.center,
              style:
                  (countdown > 0
                          ? Theme.of(context).textTheme.displaySmall
                          : Theme.of(context).textTheme.titleMedium)
                      ?.copyWith(
                        color: stateColor,
                        fontWeight: FontWeight.w800,
                      ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SensorConnectionCard extends StatelessWidget {
  const _SensorConnectionCard({
    required this.title,
    required this.result,
    required this.label,
    required this.connected,
    required this.busy,
    required this.onConnect,
    required this.onDisconnect,
  });

  final String title;
  final ScanResult? result;
  final String? label;
  final bool connected;
  final bool busy;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final found = result != null;
    final stateText = connected
        ? 'Connected'
        : found
        ? 'Found'
        : 'Not found';
    final stateColor = connected
        ? scheme.primary
        : found
        ? const Color(0xFF1F9D55)
        : scheme.onSurfaceVariant;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(
          color: connected ? scheme.primary : scheme.outlineVariant,
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            connected ? Icons.bluetooth_connected : Icons.sensors,
            color: connected ? scheme.primary : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  stateText,
                  style: TextStyle(
                    color: stateColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  found ? label! : 'Not found',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: found ? scheme.onSurface : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (connected)
            OutlinedButton(
              onPressed: busy ? null : onDisconnect,
              child: const Text('Disconnect'),
            )
          else
            FilledButton(
              onPressed: found && !busy ? onConnect : null,
              child: const Text('Connect'),
            ),
        ],
      ),
    );
  }
}

class _SessionTile extends StatelessWidget {
  const _SessionTile({required this.session});

  final _SensorSession session;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.sensors),
      title: Text('${session.sourceTitle}: ${session.deviceName}'),
      subtitle: Text(
        'Packets: ${session.sampleCount}\n${session.device.remoteId.str}',
      ),
    );
  }
}
