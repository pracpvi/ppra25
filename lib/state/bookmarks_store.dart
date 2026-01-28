import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

class BookmarksStore extends ChangeNotifier {
  final _box = Hive.box('settings');

  /// Ensure bookmark storage exists.
  ///
  /// We store bookmark rule IDs inside the Hive `settings` box under key
  /// `bookmarks`.
  Future<void> load() async {
    if (!_box.containsKey('bookmarks')) {
      await _box.put('bookmarks', <String>[]);
    }
    notifyListeners();
  }

  List<String> get ids => (_box.get('bookmarks', defaultValue: <String>[]) as List).cast<String>();

  bool isSaved(String id) => ids.contains(id);

  Future<void> toggle(String id) async {
    final current = ids.toList();
    if (current.contains(id)) {
      current.remove(id);
    } else {
      current.insert(0, id);
    }
    await _box.put('bookmarks', current);
    notifyListeners();
  }
}
