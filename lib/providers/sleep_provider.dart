import 'package:flutter/foundation.dart';
import '../services/health_service.dart';
import '../services/firebase_service.dart';
import '../models/sleep_model.dart';

class SleepProvider extends ChangeNotifier {
  final HealthService _healthService = HealthService();
  final FirebaseService _firebaseService = FirebaseService();
  final bool _isWeb = kIsWeb;

  SleepData? _lastNightSleep;
  List<SleepData> _sleepHistory = [];
  List<SleepData> _allRecords = [];
  bool _isLoading = false;
  String? _syncMessage;
  DateTime? _selectedDate;
  SleepData? _selectedDateSleep;

  SleepData? get lastNightSleep => _lastNightSleep;
  List<SleepData> get sleepHistory => _sleepHistory;
  List<SleepData> get allRecords => _allRecords;
  bool get isLoading => _isLoading;
  String? get syncMessage => _syncMessage;
  DateTime? get selectedDate => _selectedDate;
  SleepData? get selectedDateSleep => _selectedDateSleep;

  void clearSyncMessage() {
    _syncMessage = null;
    notifyListeners();
  }

  Future<void> loadSleepData(String userId) async {
    _isLoading = true;
    _syncMessage = null;
    notifyListeners();

    _allRecords = _mergeByDay(await _firebaseService.getSleepHistory(userId));
    final now = DateTime.now();
    final last7 = now.subtract(const Duration(days: 7));
    _sleepHistory = _allRecords
        .where((r) => r.date.isAfter(last7) || r.date.isAtSameMomentAs(last7))
        .toList();

    if (!_isWeb) {
      final deviceSleep = await _healthService.getLastNightSleep(userId);
      if (deviceSleep != null) {
        final lastNightDate = deviceSleep.date;
        final existingRecords =
            await _firebaseService.getSleepRecordsForDate(userId, lastNightDate);
        final hasManualEntry =
            existingRecords.any((r) => r.source == 'manual');

        if (hasManualEntry) {
          _syncMessage = 'Manual data preserved. To replace, delete manual entry first.';
          _lastNightSleep = existingRecords.firstWhere((r) => r.source == 'manual');
        } else {
          await _firebaseService.saveSleepData(deviceSleep);
          _lastNightSleep = deviceSleep;
          _allRecords = _mergeByDay(await _firebaseService.getSleepHistory(userId));
          final last7b = now.subtract(const Duration(days: 7));
          _sleepHistory = _allRecords
              .where((r) => r.date.isAfter(last7b) || r.date.isAtSameMomentAs(last7b))
              .toList();
        }
      } else {
        // No fresh device sleep — only show a cached record if it's actually
        // recent, so we never pass off week-old data as "last night".
        _lastNightSleep = _recentSleepOrNull(now);
      }
    } else {
      _lastNightSleep = _recentSleepOrNull(now);
    }

    _isLoading = false;
    notifyListeners();
  }

  /// The most recent stored sleep record, but only if it's from the last ~2
  /// days; otherwise null (so the dashboard shows "no data" rather than stale).
  SleepData? _recentSleepOrNull(DateTime now) {
    if (_allRecords.isEmpty) return null;
    final sorted = [..._allRecords]..sort((a, b) => b.date.compareTo(a.date));
    final latest = sorted.first;
    if (now.difference(latest.date).inHours <= 48) return latest;
    return null;
  }

  /// Collapses multiple stored records on the same calendar day (e.g. a nap
  /// and an overnight sleep saved separately, or leftover duplicates from
  /// before same-day bouts were combined at the source) into a single
  /// summed entry, so history/charts show one row per day.
  List<SleepData> _mergeByDay(List<SleepData> records) {
    if (records.isEmpty) return records;
    final byDay = <DateTime, List<SleepData>>{};
    for (final r in records) {
      final key = DateTime(r.date.year, r.date.month, r.date.day);
      byDay.putIfAbsent(key, () => []).add(r);
    }

    final merged = <SleepData>[];
    byDay.forEach((day, group) {
      if (group.length == 1) {
        merged.add(group.first);
        return;
      }
      final manual = group.where((r) => r.source == 'manual');
      final totalHours = group.fold(0.0, (sum, r) => sum + r.hoursSlept);
      merged.add(SleepData(
        id: group.first.id,
        userId: group.first.userId,
        date: day,
        hoursSlept: totalHours,
        deepSleepMinutes: group.fold(0, (s, r) => s + r.deepSleepMinutes),
        lightSleepMinutes: group.fold(0, (s, r) => s + r.lightSleepMinutes),
        remSleepMinutes: group.fold(0, (s, r) => s + r.remSleepMinutes),
        awakeMinutes: group.fold(0, (s, r) => s + r.awakeMinutes),
        quality: totalHours >= 7
            ? 'good'
            : totalHours >= 5
                ? 'moderate'
                : 'poor',
        source: manual.isNotEmpty ? 'manual' : group.first.source,
      ));
    });

    merged.sort((a, b) => b.date.compareTo(a.date));
    return merged;
  }

  Future<void> loadSleepDataForDate(String userId, DateTime date) async {
    _selectedDate = date;
    final records =
        await _firebaseService.getSleepRecordsForDate(userId, date);
    _selectedDateSleep = records.isNotEmpty ? records.first : null;
    notifyListeners();
  }

  Future<void> logManualSleep({
    required String userId,
    required DateTime date,
    required double hours,
    double deepSleepMinutes = 0,
  }) async {
    final sleepData = SleepData(
      id: 'sleep_manual_${userId}_${date.toIso8601String()}_${DateTime.now().millisecondsSinceEpoch}',
      userId: userId,
      date: date,
      hoursSlept: hours,
      deepSleepMinutes: deepSleepMinutes.round(),
      quality: hours >= 7
          ? 'good'
          : hours >= 5
          ? 'moderate'
          : 'poor',
      source: 'manual',
    );
    await _firebaseService.saveSleepData(sleepData);
    _allRecords.insert(0, sleepData);
    final last7 = DateTime.now().subtract(const Duration(days: 7));
    _sleepHistory = _allRecords
        .where((r) => r.date.isAfter(last7) || r.date.isAtSameMomentAs(last7))
        .toList();
    _lastNightSleep = sleepData;
    _syncMessage = null;
    notifyListeners();
  }

  SleepData? findRecordByDate(DateTime date) {
    final startOfDay = DateTime(date.year, date.month, date.day);
    return _allRecords.cast<SleepData?>().firstWhere(
      (r) =>
          r!.date.year == startOfDay.year &&
          r.date.month == startOfDay.month &&
          r.date.day == startOfDay.day,
      orElse: () => null,
    );
  }

  Future<void> deleteSleepRecord(String userId, SleepData sleepData) async {
    await _firebaseService.deleteSleepData(userId, sleepData.id);
    _allRecords.removeWhere((r) => r.id == sleepData.id);
    _sleepHistory.removeWhere((r) => r.id == sleepData.id);
    if (_lastNightSleep?.id == sleepData.id) {
      _lastNightSleep = _allRecords.isNotEmpty ? _allRecords.first : null;
    }
    if (_selectedDateSleep?.id == sleepData.id) {
      _selectedDateSleep = null;
    }
    notifyListeners();
  }
}
