import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_logger.dart';
import '../protocol/models.dart';

enum StreamQualityPreset {
  auto('Auto (Adaptive)', 60, 8000),
  high('Ultra · 60 fps (12 Mbps)', 60, 12000),
  balanced('Balanced · 30 fps (4 Mbps)', 30, 4000),
  low('Data Saver · 15 fps (1.5 Mbps)', 15, 1500);

  final String label;
  final int targetFps;
  final int maxBitrateKbps;

  const StreamQualityPreset(this.label, this.targetFps, this.maxBitrateKbps);
}

class AppSettings {
  final PointerInputMode defaultInputMode;
  final StreamQualityPreset qualityPreset;
  final bool hapticsEnabled;
  final bool startAudioMuted;
  final double trackpadSensitivity;
  final double scrollSensitivity;
  final bool requireBiometricsOnOpen;
  final bool hasSeenGettingStarted;

  const AppSettings({
    this.defaultInputMode = PointerInputMode.trackpad,
    this.qualityPreset = StreamQualityPreset.auto,
    this.hapticsEnabled = true,
    this.startAudioMuted = false,
    this.trackpadSensitivity = 1.35,
    this.scrollSensitivity = 1.0,
    this.requireBiometricsOnOpen = false,
    this.hasSeenGettingStarted = false,
  });

  AppSettings copyWith({
    PointerInputMode? defaultInputMode,
    StreamQualityPreset? qualityPreset,
    bool? hapticsEnabled,
    bool? startAudioMuted,
    double? trackpadSensitivity,
    double? scrollSensitivity,
    bool? requireBiometricsOnOpen,
    bool? hasSeenGettingStarted,
  }) {
    return AppSettings(
      defaultInputMode: defaultInputMode ?? this.defaultInputMode,
      qualityPreset: qualityPreset ?? this.qualityPreset,
      hapticsEnabled: hapticsEnabled ?? this.hapticsEnabled,
      startAudioMuted: startAudioMuted ?? this.startAudioMuted,
      trackpadSensitivity: trackpadSensitivity ?? this.trackpadSensitivity,
      scrollSensitivity: scrollSensitivity ?? this.scrollSensitivity,
      requireBiometricsOnOpen:
          requireBiometricsOnOpen ?? this.requireBiometricsOnOpen,
      hasSeenGettingStarted:
          hasSeenGettingStarted ?? this.hasSeenGettingStarted,
    );
  }

  Map<String, dynamic> toJson() => {
        'default_input_mode': defaultInputMode.name,
        'quality_preset': qualityPreset.name,
        'haptics_enabled': hapticsEnabled,
        'start_audio_muted': startAudioMuted,
        'trackpad_sensitivity': trackpadSensitivity,
        'scroll_sensitivity': scrollSensitivity,
        'require_biometrics': requireBiometricsOnOpen,
        'has_seen_getting_started': hasSeenGettingStarted,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final modeName = json['default_input_mode'] as String?;
    final presetName = json['quality_preset'] as String?;
    return AppSettings(
      defaultInputMode: modeName == PointerInputMode.touch.name
          ? PointerInputMode.touch
          : PointerInputMode.trackpad,
      qualityPreset: StreamQualityPreset.values
              .where((p) => p.name == presetName)
              .firstOrNull ??
          StreamQualityPreset.auto,
      hapticsEnabled: json['haptics_enabled'] as bool? ?? true,
      startAudioMuted: json['start_audio_muted'] as bool? ?? false,
      trackpadSensitivity:
          ((json['trackpad_sensitivity'] as num?)?.toDouble() ?? 1.35)
              .clamp(0.5, 2.5),
      scrollSensitivity:
          ((json['scroll_sensitivity'] as num?)?.toDouble() ?? 1.0)
              .clamp(0.5, 2.5),
      requireBiometricsOnOpen: json['require_biometrics'] as bool? ?? false,
      hasSeenGettingStarted:
          json['has_seen_getting_started'] as bool? ?? false,
    );
  }
}

class AppSettingsStore {
  static const _key = 'pocketdesk_app_settings_v1';
  static const _bioLegacyKey = 'require_biometrics';

  Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw != null && raw.isNotEmpty) {
      try {
        return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (e) {
        AppLogger.warn('settings', 'Corrupt app settings JSON; falling back: $e');
      }
    }
    final legacyBio = prefs.getBool(_bioLegacyKey) ?? false;
    return AppSettings(requireBiometricsOnOpen: legacyBio);
  }

  Future<void> save(AppSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(settings.toJson()));
    await prefs.setBool(_bioLegacyKey, settings.requireBiometricsOnOpen);
  }
}
