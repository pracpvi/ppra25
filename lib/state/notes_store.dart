import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

class NotesStore extends ChangeNotifier {
  final _box = Hive.box('settings');

  /// No-op loader (notes are stored per-key and lazily accessed).
  Future<void> load() async {
    // Ensure the box exists; opened in main().
    notifyListeners();
  }

  String noteFor(String ruleId) => (_box.get('note_$ruleId', defaultValue: '') as String);

  bool hasNote(String ruleId) => noteFor(ruleId).trim().isNotEmpty;

  Future<void> setNote(String ruleId, String note) async {
    await _box.put('note_$ruleId', note);
    notifyListeners();
  }
}
