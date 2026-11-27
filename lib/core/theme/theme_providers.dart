import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../cache/local_cache_service.dart';

class ThemeModeNotifier extends StateNotifier<ThemeMode> {
  ThemeModeNotifier(this._cache) : super(_cache.getThemeMode());

  final LocalCacheService _cache;

  Future<void> setThemeMode(ThemeMode mode) async {
    state = mode;
    await _cache.setThemeMode(mode);
  }
}

/// Persisted [ThemeMode] across app restarts (preserved on sign-out).
final themeModeProvider =
    StateNotifierProvider<ThemeModeNotifier, ThemeMode>((ref) {
  return ThemeModeNotifier(ref.watch(localCacheServiceProvider));
});
