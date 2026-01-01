import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:opus_dart/opus_dart.dart';

/// Decodes Opus audio frames to raw PCM16 bytes
class OpusAudioDecoder {
  final int sampleRate;
  final int channels;
  late final SimpleOpusDecoder _decoder;

  OpusAudioDecoder({
    this.sampleRate = 16000,
    this.channels = 1,
  }) {
    _decoder = SimpleOpusDecoder(sampleRate: sampleRate, channels: channels);
  }

  /// Decode a single Opus frame to PCM16 bytes (little-endian)
  Uint8List decode(Uint8List opusFrame) {
    try {
      final pcmSamples = _decoder.decode(input: opusFrame);
      return _int16ListToBytes(pcmSamples);
    } catch (e) {
      debugPrint('[OpusDecoder] Failed to decode frame: $e');
      return Uint8List(0);
    }
  }

  /// Decode multiple Opus frames to PCM16 bytes
  Uint8List decodeFrames(List<Uint8List> frames) {
    final List<int> allPcmSamples = [];
    for (final frame in frames) {
      try {
        final pcmSamples = _decoder.decode(input: frame);
        allPcmSamples.addAll(pcmSamples);
      } catch (e) {
        debugPrint('[OpusDecoder] Failed to decode frame: $e');
      }
    }
    return _int16ListToBytes(Int16List.fromList(allPcmSamples));
  }

  /// Convert Int16List to Uint8List (little-endian PCM16)
  Uint8List _int16ListToBytes(Int16List samples) {
    final bytes = Uint8List(samples.length * 2);
    final byteData = ByteData.view(bytes.buffer);
    for (int i = 0; i < samples.length; i++) {
      byteData.setInt16(i * 2, samples[i], Endian.little);
    }
    return bytes;
  }
}
