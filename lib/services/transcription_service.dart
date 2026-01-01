import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Transcript segment from STT service
class TranscriptSegment {
  final String text;
  final double start;
  final double end;
  final bool isFinal;

  TranscriptSegment({
    required this.text,
    required this.start,
    required this.end,
    this.isFinal = false,
  });

  factory TranscriptSegment.fromDeepgram(Map<String, dynamic> json) {
    final channel = json['channel'] as Map<String, dynamic>?;
    final alternatives = channel?['alternatives'] as List<dynamic>?;
    final transcript = alternatives?.firstOrNull?['transcript'] as String? ?? '';

    return TranscriptSegment(
      text: transcript,
      start: (json['start'] as num?)?.toDouble() ?? 0.0,
      end: (json['duration'] as num?)?.toDouble() ?? 0.0,
      isFinal: json['is_final'] as bool? ?? false,
    );
  }
}

enum TranscriptionState { disconnected, connecting, connected, error }

/// Service for streaming audio to Deepgram and receiving transcriptions
class TranscriptionService extends ChangeNotifier {
  WebSocketChannel? _channel;
  TranscriptionState _state = TranscriptionState.disconnected;
  final List<TranscriptSegment> _segments = [];
  String _currentTranscript = '';
  String? _error;

  final String apiKey;
  final String language;
  final int sampleRate;

  TranscriptionState get state => _state;
  List<TranscriptSegment> get segments => List.unmodifiable(_segments);
  String get currentTranscript => _currentTranscript;
  String? get error => _error;

  TranscriptionService({
    required this.apiKey,
    this.language = 'en',
    this.sampleRate = 16000,
  });

  /// Connect to Deepgram WebSocket API
  Future<bool> connect() async {
    if (_state == TranscriptionState.connected) return true;

    try {
      _state = TranscriptionState.connecting;
      _error = null;
      notifyListeners();

      final uri = Uri.parse(
        'wss://api.deepgram.com/v1/listen'
        '?model=nova-2'
        '&language=$language'
        '&sample_rate=$sampleRate'
        '&encoding=linear16'
        '&channels=1'
        '&punctuate=true'
        '&interim_results=true',
      );

      _channel = WebSocketChannel.connect(
        uri,
        protocols: ['token', apiKey],
      );

      // Wait for connection
      await _channel!.ready;

      // Listen for messages
      _channel!.stream.listen(
        _handleMessage,
        onError: _handleError,
        onDone: _handleDone,
      );

      _state = TranscriptionState.connected;
      notifyListeners();
      debugPrint('[Transcription] Connected to Deepgram');
      return true;
    } catch (e) {
      _state = TranscriptionState.error;
      _error = e.toString();
      notifyListeners();
      debugPrint('[Transcription] Connection failed: $e');
      return false;
    }
  }

  /// Send audio bytes to Deepgram
  void sendAudio(Uint8List pcmBytes) {
    if (_state != TranscriptionState.connected || _channel == null) return;

    try {
      _channel!.sink.add(pcmBytes);
    } catch (e) {
      debugPrint('[Transcription] Failed to send audio: $e');
    }
  }

  /// Disconnect from Deepgram
  Future<void> disconnect() async {
    if (_channel != null) {
      // Send close message
      try {
        _channel!.sink.add(jsonEncode({'type': 'CloseStream'}));
      } catch (_) {}

      await _channel!.sink.close();
      _channel = null;
    }
    _state = TranscriptionState.disconnected;
    notifyListeners();
  }

  /// Clear all transcripts
  void clearTranscripts() {
    _segments.clear();
    _currentTranscript = '';
    notifyListeners();
  }

  void _handleMessage(dynamic message) {
    try {
      final data = jsonDecode(message as String) as Map<String, dynamic>;
      final type = data['type'] as String?;

      if (type == 'Results') {
        final segment = TranscriptSegment.fromDeepgram(data);

        if (segment.text.isNotEmpty) {
          if (segment.isFinal) {
            _segments.add(segment);
            _currentTranscript = _segments.map((s) => s.text).join(' ');
          }
          notifyListeners();
          debugPrint('[Transcription] ${segment.isFinal ? "FINAL" : "interim"}: ${segment.text}');
        }
      }
    } catch (e) {
      debugPrint('[Transcription] Failed to parse message: $e');
    }
  }

  void _handleError(dynamic error) {
    _state = TranscriptionState.error;
    _error = error.toString();
    notifyListeners();
    debugPrint('[Transcription] Error: $error');
  }

  void _handleDone() {
    _state = TranscriptionState.disconnected;
    notifyListeners();
    debugPrint('[Transcription] Connection closed');
  }

  @override
  void dispose() {
    disconnect();
    super.dispose();
  }
}
