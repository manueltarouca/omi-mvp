import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:opus_flutter/opus_flutter.dart' as opus_flutter;
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import 'services/ble_service.dart';
import 'services/audio_decoder.dart';
import 'services/transcription_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Opus (mobile only)
  initOpus(await opus_flutter.load());

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => BleService()),
        ChangeNotifierProvider(
          create: (_) => TranscriptionService(
            // Pass via: flutter run --dart-define=DEEPGRAM_API_KEY=your_key
            apiKey: const String.fromEnvironment('DEEPGRAM_API_KEY'),
          ),
        ),
      ],
      child: MaterialApp(
        title: 'Omi MVP',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
          useMaterial3: true,
        ),
        home: const HomePage(),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  StreamSubscription<List<int>>? _audioSubscription;
  OpusAudioDecoder? _decoder;
  bool _isTranscribing = false;

  @override
  void initState() {
    super.initState();
    _requestPermissions();
  }

  Future<void> _requestPermissions() async {
    await [
      Permission.bluetooth,
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
  }

  Future<void> _startTranscription() async {
    final bleService = context.read<BleService>();
    final transcriptionService = context.read<TranscriptionService>();

    if (bleService.connectionState != BleConnectionState.connected) {
      _showSnackBar('Please connect to a device first');
      return;
    }

    if (transcriptionService.apiKey.isEmpty) {
      _showSnackBar('Please set DEEPGRAM_API_KEY');
      return;
    }

    // Connect to Deepgram
    final connected = await transcriptionService.connect();
    if (!connected) {
      _showSnackBar('Failed to connect to Deepgram');
      return;
    }

    // Initialize decoder
    _decoder = OpusAudioDecoder(sampleRate: 16000, channels: 1);

    // Subscribe to audio stream
    _audioSubscription = await bleService.subscribeToAudio(
      onAudioReceived: (List<int> audioBytes) {
        if (audioBytes.length <= 3) return;

        // Omi sends 3-byte header: strip it to get Opus frame
        final opusFrame = Uint8List.fromList(audioBytes.sublist(3));

        // Decode Opus to PCM
        final pcmBytes = _decoder!.decode(opusFrame);
        if (pcmBytes.isEmpty) return;

        // Send to Deepgram
        transcriptionService.sendAudio(pcmBytes);
      },
    );

    setState(() => _isTranscribing = true);
  }

  Future<void> _stopTranscription() async {
    await _audioSubscription?.cancel();
    _audioSubscription = null;

    await context.read<TranscriptionService>().disconnect();

    setState(() => _isTranscribing = false);
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    _audioSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Omi MVP'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: Column(
        children: [
          // Connection status
          _buildConnectionStatus(),

          const Divider(),

          // Device list or transcript
          Expanded(
            child: Consumer<BleService>(
              builder: (context, bleService, _) {
                if (bleService.connectionState ==
                    BleConnectionState.connected) {
                  return _buildTranscriptView();
                }
                return _buildDeviceList(bleService);
              },
            ),
          ),
        ],
      ),
      floatingActionButton: _buildFab(),
    );
  }

  Widget _buildConnectionStatus() {
    return Consumer<BleService>(
      builder: (context, bleService, _) {
        final device = bleService.connectedDevice;
        final state = bleService.connectionState;

        return Container(
          padding: const EdgeInsets.all(16),
          color: state == BleConnectionState.connected
              ? Colors.green.shade100
              : Colors.grey.shade200,
          child: Row(
            children: [
              Icon(
                state == BleConnectionState.connected
                    ? Icons.bluetooth_connected
                    : Icons.bluetooth_disabled,
                color: state == BleConnectionState.connected
                    ? Colors.green
                    : Colors.grey,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      state == BleConnectionState.connected
                          ? device?.platformName ?? 'Connected'
                          : state == BleConnectionState.connecting
                          ? 'Connecting...'
                          : 'Not connected',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    if (state == BleConnectionState.connected)
                      Text(
                        'Battery: ${bleService.batteryLevel}% | Codec: ${bleService.audioCodec.name}',
                        style: TextStyle(
                          color: Colors.grey.shade700,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
              if (state == BleConnectionState.connected)
                TextButton(
                  onPressed: () async {
                    await _stopTranscription();
                    await bleService.disconnect();
                  },
                  child: const Text('Disconnect'),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDeviceList(BleService bleService) {
    if (bleService.isScanning) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Scanning for Omi devices...'),
          ],
        ),
      );
    }

    if (bleService.scanResults.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.bluetooth_searching,
              size: 64,
              color: Colors.grey.shade400,
            ),
            const SizedBox(height: 16),
            const Text('No devices found'),
            const SizedBox(height: 8),
            const Text(
              'Make sure your Omi device is on',
              style: TextStyle(color: Colors.grey),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      itemCount: bleService.scanResults.length,
      itemBuilder: (context, index) {
        final result = bleService.scanResults[index];
        return ListTile(
          leading: const Icon(Icons.bluetooth),
          title: Text(
            result.device.platformName.isNotEmpty
                ? result.device.platformName
                : 'Unknown Device',
          ),
          subtitle: Text('RSSI: ${result.rssi} dBm'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => bleService.connect(result.device),
        );
      },
    );
  }

  Widget _buildTranscriptView() {
    return Consumer<TranscriptionService>(
      builder: (context, transcriptionService, _) {
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _isTranscribing ? Colors.red : Colors.grey,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _isTranscribing ? 'Recording...' : 'Ready to record',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  if (transcriptionService.segments.isNotEmpty)
                    TextButton(
                      onPressed: () => transcriptionService.clearTranscripts(),
                      child: const Text('Clear'),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Expanded(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SingleChildScrollView(
                    child: Text(
                      transcriptionService.currentTranscript.isEmpty
                          ? 'Transcript will appear here...'
                          : transcriptionService.currentTranscript,
                      style: TextStyle(
                        fontSize: 16,
                        color: transcriptionService.currentTranscript.isEmpty
                            ? Colors.grey
                            : Colors.black,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFab() {
    return Consumer<BleService>(
      builder: (context, bleService, _) {
        if (bleService.connectionState != BleConnectionState.connected) {
          // Scan button
          return FloatingActionButton.extended(
            onPressed: bleService.isScanning
                ? null
                : () => bleService.startScan(),
            icon: const Icon(Icons.bluetooth_searching),
            label: Text(bleService.isScanning ? 'Scanning...' : 'Scan'),
          );
        }

        // Record button
        return FloatingActionButton.extended(
          onPressed: _isTranscribing ? _stopTranscription : _startTranscription,
          backgroundColor: _isTranscribing ? Colors.red : null,
          icon: Icon(_isTranscribing ? Icons.stop : Icons.mic),
          label: Text(_isTranscribing ? 'Stop' : 'Start'),
        );
      },
    );
  }
}
