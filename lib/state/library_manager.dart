import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:hive_flutter/hive_flutter.dart';
// `unawaited` is not consistently exported across meta versions in build runners.
// We provide a tiny local shim instead.

import '../data/models.dart';
import '../app/settings_controller.dart';

// ignore: unused_element
void unawaited(Future<void> future) {}

/// Controls what fields are searched when the user types a query.
enum SearchScope { all, number, title, tags, fullText }

/// A library/jurisdiction option shown in dropdowns.
class LibraryOption {
  final String id;
  final String title;
  final String assetPath;
  final String badge; // e.g., FEDERAL, PUNJAB

  const LibraryOption({
    required this.id,
    required this.title,
    required this.assetPath,
    required this.badge,
  });
}

/// Loads and caches PPRA rule libraries (Federal + Provinces).
///
/// Key design goals:
/// - **Fast** after first open (Hive cache)
/// - **Offline-first** (all assets bundled)
/// - **Deterministic** (no network dependency)
class LibraryManager extends ChangeNotifier {
  final SettingsController settings;

  LibraryManager({required this.settings});

  /// A curated list used by the UI for selection + comparison.
  static const List<LibraryOption> kLibraries = [
    LibraryOption(
      id: 'federal_ppra',
      title: 'Federal PPRA (Pakistan)',
      assetPath: 'assets/rules/federal.json',
      badge: 'FEDERAL',
    ),
    LibraryOption(
      id: 'punjab_ppra',
      title: 'Punjab PPRA',
      assetPath: 'assets/rules/punjab.json',
      badge: 'PUNJAB',
    ),
    LibraryOption(
      id: 'sindh_sppra',
      title: 'Sindh SPPRA',
      assetPath: 'assets/rules/sindh.json',
      badge: 'SINDH',
    ),
    LibraryOption(
      id: 'kp_kppra',
      title: 'Khyber Pakhtunkhwa KPPRA',
      assetPath: 'assets/rules/kp.json',
      badge: 'KP',
    ),
    LibraryOption(
      id: 'balochistan_bppra',
      title: 'Balochistan BPPRA',
      assetPath: 'assets/rules/balochistan.json',
      badge: 'BALOCHISTAN',
    ),
  ];

  List<LibraryOption> get libraries => kLibraries;

  /// Human-readable meta (About screen).
  LibraryMeta? meta;

  /// Currently selected library id.
  String currentLibraryId = 'federal_ppra';

  /// In-memory rules cache (already parsed).
  final Map<String, List<PPRARule>> _rulesByLib = {};

  /// Fingerprint of bundled asset used for cache validation and display.
  final Map<String, String> _fingerprints = {};

  bool _metaLoaded = false;
  bool loading = false;
  String? error;

  /// Loads meta only (fast). The UI can render while rules load in background.
  Future<void> loadMetaOnly() async {
    if (_metaLoaded) return;
    try {
      final raw = await rootBundle.loadString('assets/meta/library.json');
      final j = jsonDecode(raw) as Map<String, dynamic>;
      meta = LibraryMeta.fromJson(j);
      _metaLoaded = true;
      notifyListeners();
    } catch (e) {
      // Meta isn't critical. Don't crash the app for it.
      if (kDebugMode) {
        debugPrint('Meta load failed: $e');
      }
    }
  }

  /// Preloads rules for the current library (used at app startup).
  Future<void> warmUp() async {
    await loadMetaOnly();
    unawaited(loadLibrary(currentLibraryId));
  }

  /// Gets currently selected rules (may be empty if still loading).
  List<PPRARule> get rules => _rulesByLib[currentLibraryId] ?? const [];


  /// Fingerprint of the currently selected library (bundled asset fingerprint).
  String get fingerprint => _fingerprints[currentLibraryId] ?? '';

  /// Gets rules for a specific library.
  List<PPRARule> rulesFor(String libraryId) => _rulesByLib[libraryId] ?? const [];

  /// Ensures a library is loaded and returns its rules (for FutureBuilder usage).
  Future<List<PPRARule>> getRulesFor(String libraryId) async {
    await loadLibrary(libraryId);
    return rulesFor(libraryId);
  }

  /// Switches current library and ensures it is loaded (cached or from assets).
  Future<void> switchLibrary(String libraryId) async {
    currentLibraryId = libraryId;
    notifyListeners();
    await loadLibrary(libraryId);
  }

  Future<void> loadLibrary(String libraryId) async {
    if (_rulesByLib.containsKey(libraryId)) return;

    final lib = kLibraries.firstWhere(
      (l) => l.id == libraryId,
      orElse: () => kLibraries.first,
    );

    loading = true;
    error = null;
    notifyListeners();

    try {
      // 1) Try Hive cache first
      final box = await Hive.openBox('rules_cache');
      final cacheKey = 'rules_${lib.id}';
      final fpKey = 'fp_${lib.id}';

      // Fingerprint of bundled asset (fast heuristic). If it matches, use cache.
      final bundledFp = await _assetFingerprint(lib.assetPath);
      _fingerprints[lib.id] = bundledFp;
      final cachedFp = box.get(fpKey) as String?;

      if (cachedFp == bundledFp) {
        final cached = box.get(cacheKey);
        if (cached is List) {
          final parsed = cached
              .map((e) => PPRARule.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList(growable: false);
          _rulesByLib[lib.id] = parsed;
          loading = false;
          notifyListeners();
          return;
        }
      }

      // 2) Load bundled asset and parse
      final raw = await rootBundle.loadString(lib.assetPath);
      final parsed = await compute(_parseRulesJson, raw);

      _rulesByLib[lib.id] = parsed;

      // 3) Persist to Hive for next launches
      final serial = parsed.map((r) => {
            'id': r.id,
            'ruleNumber': r.ruleNumber,
            'title': r.title,
            'summary': r.summary,
            'fullText': r.fullText,
            'tags': r.tags,
            'officialSourceUrl': r.officialSourceUrl,
            'sourcePdf': r.sourcePdf,
          }).toList(growable: false);

      await box.put(cacheKey, serial);
      await box.put(fpKey, bundledFp);

      loading = false;
      notifyListeners();
    } catch (e) {
      loading = false;
      error = e.toString();
      if (kDebugMode) {
        debugPrint('Library load failed ($libraryId): $e');
      }
      notifyListeners();
    }
  }

  /// A lightweight fingerprint based on asset size + first N chars hash.

/// Finds a rule by its stable id across any loaded library.
/// Returns null if the rule isn't currently in memory.
PPRARule? byId(String id) {
  for (final entry in _rulesByLib.entries) {
    for (final r in entry.value) {
      if (r.id == id) return r;
    }
  }
  return null;
}

/// Performs a lightweight in-memory search.
/// This intentionally avoids any network/AI magic to keep it fast and offline-friendly.
List<PPRARule> search(
  String query, {
  SearchScope scope = SearchScope.all,
  String? libraryId,
  int limit = 200,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];

  final libs = libraryId == null ? _rulesByLib.keys.toList() : [libraryId];
  final out = <PPRARule>[];

  bool matches(PPRARule r) {
    final num = r.ruleNumber.toLowerCase();
    final title = r.title.toLowerCase();
    final tags = r.tags.join(' ').toLowerCase();
    final full = r.fullText.toLowerCase();

    switch (scope) {
      case SearchScope.number:
        return num.contains(q);
      case SearchScope.title:
        return title.contains(q);
      case SearchScope.tags:
        return tags.contains(q);
      case SearchScope.fullText:
        return full.contains(q);
      case SearchScope.all:
        return num.contains(q) || title.contains(q) || tags.contains(q) || full.contains(q);
    }
  }

  for (final lib in libs) {
    final list = _rulesByLib[lib] ?? const <PPRARule>[];
    for (final r in list) {
      if (matches(r)) {
        out.add(r);
        if (out.length >= limit) return out;
      }
    }
  }
  return out;
}

/// Returns all match start offsets for [needle] inside [haystack], case-insensitive.
List<int> matchOffsets(String haystack, String needle) {
  final h = haystack.toLowerCase();
  final n = needle.toLowerCase();
  if (n.trim().isEmpty) return const [];
  final out = <int>[];
  var start = 0;
  while (true) {
    final idx = h.indexOf(n, start);
    if (idx < 0) break;
    out.add(idx);
    start = idx + n.length;
    if (out.length > 5000) break; // safety guard
  }
  return out;
}

/// Clears a library from memory so it will be reloaded from cache/assets next time.
Future<void> reload([String? libraryId]) async {
  final id = libraryId ?? currentLibraryId;
  _rulesByLib.remove(id);
  notifyListeners();
  await loadLibrary(id);
}

  Future<String> _assetFingerprint(String assetPath) async {
    final raw = await rootBundle.loadString(assetPath);
    final sample = raw.length <= 4096 ? raw : raw.substring(0, 4096);
    return '${raw.length}_${_fnv1a(sample)}';
  }
}

/// Isolate parser for bundled rule libraries.
List<PPRARule> _parseRulesJson(String raw) {
  final root = jsonDecode(raw) as Map<String, dynamic>;
  final jurisdiction = (root['jurisdiction'] ?? '').toString();

  final docs = (root['documents'] ?? []) as List;
  final out = <PPRARule>[];

  for (final d in docs) {
    final doc = Map<String, dynamic>.from(d as Map);
    final docTitle = (doc['title'] ?? '').toString();
    final sections = (doc['sections'] ?? []) as List;

    for (final s in sections) {
      final sec = Map<String, dynamic>.from(s as Map);
      final number = (sec['number'] ?? '').toString().trim();
      final title = (sec['title'] ?? docTitle).toString().trim();
      final text = (sec['text'] ?? '').toString().trim();

      // A short “summary” that isn't garbage: first sentence-ish.
      final summary = _smartSummary(text);

      final id = '${jurisdiction}_${docTitle}_$number'.replaceAll(RegExp(r'\s+'), '_');
      out.add(PPRARule(
        id: id,
        ruleNumber: number,
        title: title.isEmpty ? docTitle : title,
        summary: summary,
        fullText: text,
        tags: <String>[
          jurisdiction,
          if (docTitle.isNotEmpty) docTitle,
          'PPRA',
        ],
        officialSourceUrl: '',
        sourcePdf: '',
      ));
    }
  }
  return out;
}

String _smartSummary(String text) {
  if (text.isEmpty) return '';
  final cleaned = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned.length <= 220) return cleaned;

  // Try to cut at a sentence boundary.
  final idx = cleaned.indexOf(RegExp(r'[\.!?]\s'));
  if (idx > 40 && idx < 220) return cleaned.substring(0, idx + 1);
  return cleaned.substring(0, 220).trimRight() + '…';
}

// FNV-1a 64-bit hash for quick fingerprinting.
String _fnv1a(String input) {
  const int fnvPrime = 1099511628211;
  int hash = 1469598103934665603;

  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * fnvPrime) & 0xFFFFFFFFFFFFFFFF;
  }
  return hash.toRadixString(16);
}