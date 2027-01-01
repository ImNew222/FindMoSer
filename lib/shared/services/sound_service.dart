import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Plays subtle UI and attendance-scan sound effects with a user mute toggle.
class SoundService {
  SoundService._();
  static final SoundService instance = SoundService._();

  static const _prefKey = 'sound_effects_enabled';
  final ValueNotifier<bool> enabled = ValueNotifier<bool>(true);
  AudioPlayer? _player;

  bool get _isTestBinding {
    try {
      return WidgetsBinding.instance.runtimeType.toString().contains('Test');
    } catch (_) {
      return true;
    }
  }

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled.value = prefs.getBool(_prefKey) ?? true;
    } catch (_) {
      enabled.value = true;
    }
  }

  Future<void> setEnabled(bool value) async {
    enabled.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKey, value);
    } catch (_) {}
    if (value) unawaited(playTap());
  }

  Future<void> playTap() async {
    if (!enabled.value) return;
    if (!kIsWeb && !_isTestBinding) {
      unawaited(HapticFeedback.selectionClick());
    }
    await _play('audio/tap.mp3', volume: 0.45);
  }

  Future<void> playScanStart() => _play('audio/scan_start.mp3', volume: 0.65);

  Future<void> playSuccess() => _play('audio/success.mp3', volume: 0.85);

  Future<void> playError() => _play('audio/error.mp3', volume: 0.70);

  Future<void> _play(String assetPath, {required double volume}) async {
    if (!enabled.value || _isTestBinding) return;
    try {
      final player = _player ??= AudioPlayer();
      await player.stop();
      await player.setVolume(volume);
      await player.play(AssetSource(assetPath));
    } catch (_) {
      // Ignore audio/autoplay failures so UI and tests are never interrupted.
    }
  }
}
