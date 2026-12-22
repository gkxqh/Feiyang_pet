import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../schedule/course_timetable.dart';
import '../schedule/exam_info.dart';
import '../schedule/semester_week.dart';
import '../schedule/scheduled_course.dart';

class ScheduleProvider extends ChangeNotifier {
  static const _kCourses = 'schedule.courses.v1';
  static const _kExams = 'schedule.exams.v1';
  static const _kCurrentWeek = 'schedule.currentWeek';
  static const _kSemesterStartDate = 'schedule.semesterStartDate';

  List<ScheduledCourse> _courses = [];
  List<ExamInfo> _exams = [];
  int _currentWeek = 1;
  DateTime? _semesterStartDate;
  int? _calendarTotalWeeks;
  Timer? _weekRefreshTimer;

  List<ScheduledCourse> get courses => List.unmodifiable(_courses);
  List<ExamInfo> get exams => List.unmodifiable(_exams);
  int get currentWeek => _currentWeek;
  DateTime? get semesterStartDate => _semesterStartDate;
  int? get automaticWeek {
    final startDate = _semesterStartDate;
    if (startDate == null) return null;
    return teachingWeekOf(startDate, DateTime.now()).clamp(1, 52).toInt();
  }

  int get maxSelectableWeek {
    final automatic = automaticWeek;
    var max = maxWeek;
    if (automatic != null && automatic > max) max = automatic;
    final calendarWeeks = _calendarTotalWeeks;
    if (calendarWeeks != null && calendarWeeks > max) max = calendarWeeks;
    return max;
  }

  void setCalendarTotalWeeks(int? weeks) {
    final normalized = (weeks != null && weeks > 0) ? weeks : null;
    if (_calendarTotalWeeks == normalized) return;
    _calendarTotalWeeks = normalized;
    notifyListeners();
  }

  int get maxWeek {
    var max = 1;
    for (final course in _courses) {
      for (final meeting in course.meetings) {
        for (final week in meeting.weeks) {
          if (week > max) max = week;
        }
      }
    }
    return max;
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_kCourses);
    _currentWeek = prefs.getInt(_kCurrentWeek) ?? 1;
    final storedStartDate = prefs.getString(_kSemesterStartDate);
    _semesterStartDate = storedStartDate == null
        ? null
        : _parseDate(storedStartDate);
    if (stored != null && stored.isNotEmpty) {
      try {
        final decoded = jsonDecode(stored) as List<Object?>;
        _courses = decoded
            .map(
              (course) =>
                  ScheduledCourse.fromJson(course! as Map<String, Object?>),
            )
            .toList();
      } catch (_) {
        _courses = [];
      }
    }
    final storedExams = prefs.getString(_kExams);
    if (storedExams != null && storedExams.isNotEmpty) {
      try {
        final decoded = jsonDecode(storedExams) as List<Object?>;
        _exams = decoded
            .map((e) => ExamInfo.fromJson(e! as Map<String, Object?>))
            .toList();
      } catch (_) {
        _exams = [];
      }
    }
    _currentWeek = automaticWeek ?? _clampWeek(_currentWeek);
    _scheduleWeekRefresh();
    notifyListeners();
  }

  Future<void> saveCourses(List<ScheduledCourse> courses) async {
    if (courses.isEmpty) {
      throw ArgumentError.value(courses, 'courses', '课程列表不能为空');
    }
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(
      courses.map((course) => course.toJson()).toList(),
    );
    await prefs.setString(_kCourses, encoded);
    _courses = List.of(courses);
    _currentWeek = automaticWeek ?? _clampWeek(_currentWeek);
    await prefs.setInt(_kCurrentWeek, _currentWeek);
    notifyListeners();
  }

  Future<void> saveExams(List<ExamInfo> exams) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(exams.map((exam) => exam.toJson()).toList());
    await prefs.setString(_kExams, encoded);
    _exams = List.of(exams);
    notifyListeners();
  }

  Future<void> setSemesterStartDate(DateTime date) async {
    final startDate = DateTime(date.year, date.month, date.day);
    final dateChanged = startDate != _semesterStartDate;
    _semesterStartDate = startDate;
    _currentWeek = automaticWeek!;
    _scheduleWeekRefresh();
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    if (dateChanged) {
      await prefs.setString(_kSemesterStartDate, _dateKey(startDate));
    }
    await prefs.setInt(_kCurrentWeek, _currentWeek);
  }

  Future<void> setCurrentWeek(int week) async {
    if (week < 1 || week > maxSelectableWeek || week == _currentWeek) return;
    _currentWeek = week;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kCurrentWeek, week);
  }

  Future<void> selectAutomaticWeek() async {
    final week = automaticWeek;
    if (week != null) await setCurrentWeek(week);
  }

  UpcomingClass? nextClassAt(DateTime now) {
    final startDate = _semesterStartDate;
    if (startDate == null || _isBeforeStartDate(startDate, now)) return null;

    final week = teachingWeekOf(startDate, now);
    if (week > maxWeek) return null;
    return CampusCourseTimetable.nextClassToday(
      courses: _courses,
      week: week,
      now: now,
    );
  }

  List<CourseMeeting> meetingsFor(ScheduledCourse course, int dayOfWeek) =>
      course.meetings
          .where(
            (meeting) =>
                meeting.dayOfWeek == dayOfWeek &&
                meeting.weeks.contains(_currentWeek),
          )
          .toList();

  /// 当前自动教学周的课表是否应隐藏已结课课程：
  /// - 只影响「当前教学周」视图；用户回看历史周时仍保留当时课程。
  /// - 以真实日期判断：最后一节课当天仍显示，次日起（即使还在同一教学周）隐藏。
  /// - 未设置开学日期或课程没有教学周时无法判断，保持原样。
  bool shouldHideEndedCourse(
    ScheduledCourse course, {
    required DateTime now,
    required int viewingWeek,
  }) {
    final start = _semesterStartDate;
    if (start == null) return false;
    if (viewingWeek != teachingWeekOf(start, now)) return false;
    return course.hasEndedBy(now, start);
  }

  int _clampWeek(int week) => week.clamp(1, maxSelectableWeek).toInt();

  static bool _isBeforeStartDate(DateTime startDate, DateTime date) {
    final start = DateTime.utc(startDate.year, startDate.month, startDate.day);
    final anchor = start.subtract(Duration(days: start.weekday % 7));
    final target = DateTime.utc(date.year, date.month, date.day);
    return target.isBefore(anchor);
  }

  void _scheduleWeekRefresh() {
    _weekRefreshTimer?.cancel();
    if (_semesterStartDate == null) return;

    final now = DateTime.now();
    final nextMidnight = DateTime(now.year, now.month, now.day + 1);
    _weekRefreshTimer = Timer(nextMidnight.difference(now), () {
      unawaited(_refreshWeekAtDateBoundary());
    });
  }

  Future<void> _refreshWeekAtDateBoundary() async {
    try {
      final week = automaticWeek;
      if (week != null && week != _currentWeek) {
        _currentWeek = week;
        notifyListeners();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(_kCurrentWeek, week);
      }
    } finally {
      _scheduleWeekRefresh();
    }
  }

  static String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  static DateTime _parseDate(String value) {
    final date = DateTime.parse(value);
    return DateTime(date.year, date.month, date.day);
  }

  @override
  void dispose() {
    _weekRefreshTimer?.cancel();
    super.dispose();
  }
}
