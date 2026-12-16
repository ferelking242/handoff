import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/openhands_models.dart';
import 'openhands_api.dart';

/// Persists the OpenHands token and the small amount of client configuration.
///
/// The token is a real credential, so it goes to the platform keychain when
/// available. Linux/desktop keychains are often locked in headless sessions,
/// so a preferences fallback keeps the client usable there.
class OpenHandsStore {
  OpenHandsStore({FlutterSecureStorage? secureStorage})
    : _secureStorage = secureStorage ?? const FlutterSecureStorage();

  static const String tokenKey = 'handoff.openhands.token';
  static const String baseUrlKey = 'handoff.openhands.base_url';
  static const String guardUrlKey = 'handoff.guard.url';
  static const String guardKeyKey = 'handoff.guard.key';
  static const String foldersKey = 'handoff.openhands.folders';
  static const String archivedKey = 'handoff.openhands.archived';
  static const String conversationsCacheKey =
      'handoff.openhands.conversations_cache';
  static const String collapsedFoldersKey =
      'handoff.openhands.collapsed_folders';
  static const String noFolderExpandedKey =
      'handoff.openhands.no_folder_expanded';

  final FlutterSecureStorage _secureStorage;
  SharedPreferences? _prefs;

  Future<SharedPreferences> get _preferences async =>
      _prefs ??= await SharedPreferences.getInstance();

  Future<String?> readToken() async {
    try {
      final value = await _secureStorage.read(key: tokenKey);
      if (value != null && value.isNotEmpty) return value;
    } catch (error) {
      debugPrint('OpenHandsStore: secure read failed: $error');
    }
    final prefs = await _preferences;
    final value = prefs.getString(tokenKey);
    return value == null || value.isEmpty ? null : value;
  }

  Future<void> writeToken(String token) async {
    var stored = false;
    try {
      await _secureStorage.write(key: tokenKey, value: token);
      stored = true;
    } catch (error) {
      debugPrint('OpenHandsStore: secure write failed: $error');
    }
    if (!stored) {
      final prefs = await _preferences;
      await prefs.setString(tokenKey, token);
    }
  }

  Future<void> clearToken() async {
    try {
      await _secureStorage.delete(key: tokenKey);
    } catch (error) {
      debugPrint('OpenHandsStore: secure delete failed: $error');
    }
    final prefs = await _preferences;
    await prefs.remove(tokenKey);
  }

  Future<String> readBaseUrl() async {
    final prefs = await _preferences;
    final value = prefs.getString(baseUrlKey);
    return value == null || value.trim().isEmpty
        ? OpenHandsApi.defaultBaseUrl
        : value;
  }

  Future<void> writeBaseUrl(String value) async {
    final prefs = await _preferences;
    await prefs.setString(baseUrlKey, OpenHandsApi.normalizeBaseUrl(value));
  }

  Future<GuardConfig> readGuardConfig() async {
    final prefs = await _preferences;
    String? key;
    try {
      key = await _secureStorage.read(key: guardKeyKey);
    } catch (error) {
      debugPrint('OpenHandsStore: secure read failed: $error');
    }
    key ??= prefs.getString(guardKeyKey);
    return GuardConfig(url: prefs.getString(guardUrlKey) ?? '', key: key ?? '');
  }

  Future<void> writeGuardConfig(GuardConfig config) async {
    final prefs = await _preferences;
    await prefs.setString(guardUrlKey, config.url.trim());
    final key = config.key.trim();
    var stored = false;
    try {
      await _secureStorage.write(key: guardKeyKey, value: key);
      stored = true;
    } catch (error) {
      debugPrint('OpenHandsStore: secure write failed: $error');
    }
    if (stored) {
      await prefs.remove(guardKeyKey);
    } else {
      await prefs.setString(guardKeyKey, key);
    }
  }

  Future<List<OpenHandsFolder>> readFolders() async {
    final prefs = await _preferences;
    final raw = prefs.getString(foldersKey);
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => OpenHandsFolder.fromJson(e.cast<String, dynamic>()))
          .where((folder) => folder.id.isNotEmpty)
          .toList(growable: false);
    } catch (error) {
      debugPrint('OpenHandsStore: folder read failed: $error');
      return const [];
    }
  }

  Future<void> writeFolders(List<OpenHandsFolder> folders) async {
    final prefs = await _preferences;
    await prefs.setString(
      foldersKey,
      jsonEncode(folders.map((folder) => folder.toJson()).toList()),
    );
  }

  Future<Set<String>> readCollapsedFolders() async {
    final prefs = await _preferences;
    final raw = prefs.getStringList(collapsedFoldersKey);
    return raw?.where((id) => id.isNotEmpty).toSet() ?? <String>{};
  }

  Future<void> writeCollapsedFolders(Set<String> ids) async {
    final prefs = await _preferences;
    await prefs.setStringList(collapsedFoldersKey, ids.toList(growable: false));
  }

  Future<bool> readNoFolderExpanded() async {
    final prefs = await _preferences;
    return prefs.getBool(noFolderExpandedKey) ?? true;
  }

  Future<void> writeNoFolderExpanded(bool value) async {
    final prefs = await _preferences;
    await prefs.setBool(noFolderExpandedKey, value);
  }

  Future<Set<String>> readArchivedIds() async {
    final prefs = await _preferences;
    final raw = prefs.getStringList(archivedKey);
    return raw?.where((id) => id.isNotEmpty).toSet() ?? <String>{};
  }

  Future<void> writeArchivedIds(Set<String> ids) async {
    final prefs = await _preferences;
    await prefs.setStringList(archivedKey, ids.toList(growable: false));
  }

  /// Last conversation list seen from the API. It lets the home surface paint
  /// real rows on launch instead of a spinner while `/me` and the search call
  /// are still in flight.
  Future<List<OpenHandsConversation>> readCachedConversations() async {
    final prefs = await _preferences;
    final raw = prefs.getString(conversationsCacheKey);
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => OpenHandsConversation.fromJson(e.cast<String, dynamic>()))
          .where((conversation) => conversation.id.isNotEmpty)
          .toList(growable: false);
    } catch (error) {
      debugPrint('OpenHandsStore: conversation cache read failed: $error');
      return const [];
    }
  }

  Future<void> writeCachedConversations(
    List<OpenHandsConversation> conversations,
  ) async {
    final prefs = await _preferences;
    await prefs.setString(
      conversationsCacheKey,
      jsonEncode(conversations.map((c) => c.toJson()).toList()),
    );
  }
}
