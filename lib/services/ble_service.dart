import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// Omi device BLE UUIDs
class OmiUuids {
  static const String omiService = '19b10000-e8f2-537e-4f6c-d104768a1214';
  static const String audioDataStream = '19b10001-e8f2-537e-4f6c-d104768a1214';
  static const String audioCodec = '19b10002-e8f2-537e-4f6c-d104768a1214';
  static const String batteryService = '0000180f-0000-1000-8000-00805f9b34fb';
  static const String batteryLevel = '00002a19-0000-1000-8000-00805f9b34fb';
}

enum AudioCodec { pcm8, opus, opusFS320 }

enum BleConnectionState { disconnected, connecting, connected }

class BleService extends ChangeNotifier {
  BluetoothDevice? _connectedDevice;
  BleConnectionState _connectionState = BleConnectionState.disconnected;
  StreamSubscription<List<int>>? _audioSubscription;
  List<ScanResult> _scanResults = [];
  bool _isScanning = false;
  int _batteryLevel = -1;
  AudioCodec _audioCodec = AudioCodec.opus;

  BluetoothDevice? get connectedDevice => _connectedDevice;
  BleConnectionState get connectionState => _connectionState;
  List<ScanResult> get scanResults => _scanResults;
  bool get isScanning => _isScanning;
  int get batteryLevel => _batteryLevel;
  AudioCodec get audioCodec => _audioCodec;

  /// Start scanning for Omi devices
  Future<void> startScan({Duration timeout = const Duration(seconds: 10)}) async {
    if (_isScanning) return;

    _scanResults = [];
    _isScanning = true;
    notifyListeners();

    try {
      await FlutterBluePlus.startScan(
        timeout: timeout,
        withServices: [Guid(OmiUuids.omiService)],
      );

      FlutterBluePlus.scanResults.listen((results) {
        _scanResults = results;
        notifyListeners();
      });

      await Future.delayed(timeout);
    } finally {
      await FlutterBluePlus.stopScan();
      _isScanning = false;
      notifyListeners();
    }
  }

  /// Connect to an Omi device
  Future<bool> connect(BluetoothDevice device) async {
    try {
      _connectionState = BleConnectionState.connecting;
      notifyListeners();

      await device.connect(timeout: const Duration(seconds: 10));
      _connectedDevice = device;
      _connectionState = BleConnectionState.connected;

      // Discover services
      await device.discoverServices();

      // Read audio codec
      await _readAudioCodec();

      // Read battery level
      await _readBatteryLevel();

      notifyListeners();
      debugPrint('Connected to ${device.platformName}');
      return true;
    } catch (e) {
      debugPrint('Failed to connect: $e');
      _connectionState = BleConnectionState.disconnected;
      _connectedDevice = null;
      notifyListeners();
      return false;
    }
  }

  /// Disconnect from current device
  Future<void> disconnect() async {
    await _audioSubscription?.cancel();
    _audioSubscription = null;

    await _connectedDevice?.disconnect();
    _connectedDevice = null;
    _connectionState = BleConnectionState.disconnected;
    _batteryLevel = -1;
    notifyListeners();
  }

  /// Subscribe to audio stream from device
  Future<StreamSubscription<List<int>>?> subscribeToAudio({
    required void Function(List<int> audioBytes) onAudioReceived,
  }) async {
    if (_connectedDevice == null) return null;

    try {
      final services = _connectedDevice!.servicesList;
      final omiService = services.firstWhere(
        (s) => s.uuid.str128.toLowerCase() == OmiUuids.omiService,
      );

      final audioChar = omiService.characteristics.firstWhere(
        (c) => c.uuid.str128.toLowerCase() == OmiUuids.audioDataStream,
      );

      await audioChar.setNotifyValue(true);

      _audioSubscription = audioChar.onValueReceived.listen((value) {
        if (value.isNotEmpty) {
          onAudioReceived(value);
        }
      });

      debugPrint('Subscribed to audio stream');
      return _audioSubscription;
    } catch (e) {
      debugPrint('Failed to subscribe to audio: $e');
      return null;
    }
  }

  Future<void> _readAudioCodec() async {
    if (_connectedDevice == null) return;

    try {
      final services = _connectedDevice!.servicesList;
      final omiService = services.firstWhere(
        (s) => s.uuid.str128.toLowerCase() == OmiUuids.omiService,
      );

      final codecChar = omiService.characteristics.firstWhere(
        (c) => c.uuid.str128.toLowerCase() == OmiUuids.audioCodec,
      );

      final value = await codecChar.read();
      if (value.isNotEmpty) {
        switch (value[0]) {
          case 1:
            _audioCodec = AudioCodec.pcm8;
            break;
          case 20:
            _audioCodec = AudioCodec.opus;
            break;
          case 21:
            _audioCodec = AudioCodec.opusFS320;
            break;
          default:
            _audioCodec = AudioCodec.opus;
        }
      }
      debugPrint('Audio codec: $_audioCodec');
    } catch (e) {
      debugPrint('Failed to read audio codec: $e');
    }
  }

  Future<void> _readBatteryLevel() async {
    if (_connectedDevice == null) return;

    try {
      final services = _connectedDevice!.servicesList;
      final batteryService = services.firstWhere(
        (s) => s.uuid.str128.toLowerCase() == OmiUuids.batteryService,
      );

      final batteryChar = batteryService.characteristics.firstWhere(
        (c) => c.uuid.str128.toLowerCase() == OmiUuids.batteryLevel,
      );

      final value = await batteryChar.read();
      if (value.isNotEmpty) {
        _batteryLevel = value[0];
      }
      debugPrint('Battery level: $_batteryLevel%');
    } catch (e) {
      debugPrint('Failed to read battery level: $e');
    }
  }

  @override
  void dispose() {
    disconnect();
    super.dispose();
  }
}
