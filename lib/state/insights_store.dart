import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

/// Local, non-creepy usage insights.
/// Everything stays on device unless you later wire up a proper analytics backend.
class InsightsStore extends ChangeNotifier {
  Box get _box => Hive.box('insights');

  /// Ensure expected keys exist.
  Future<void> load() async {
    await _box.put('opens', opens);
    await _box.put('searches', searches);
    await _box.put('compares', compares);
    if (_box.get('topRules') == null) {
      await _box.put('topRules', <String, int>{});
    }
    notifyListeners();
  }

  int get opens => (_box.get('opens', defaultValue: 0) as int);
  int get searches => (_box.get('searches', defaultValue: 0) as int);
  int get compares => (_box.get('compares', defaultValue: 0) as int);

  Map<String, int> get topRules {
    final raw = _box.get('topRules', defaultValue: <String, int>{});
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    }
    return {};
  }

  Future<void> recordOpen(String key) async {
    await _box.put('opens', opens + 1);
    final map = Map<String, int>.from(topRules);
    map[key] = (map[key] ?? 0) + 1;
    await _box.put('topRules', map);
    notifyListeners();
  }

  Future<void> recordSearch() async {
    await _box.put('searches', searches + 1);
    notifyListeners();
  }

  Future<void> recordCompare() async {
    await _box.put('compares', compares + 1);
    notifyListeners();
  }

  Future<void> reset() async {
    await _box.clear();
    notifyListeners();
  }
}
