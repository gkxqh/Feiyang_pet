import 'package:feiyang_pet/providers/schedule_provider.dart';
import 'package:feiyang_pet/schedule/scheduled_course.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

ScheduledCourse _course() => const ScheduledCourse(
  name: '高等数学',
  teacher: '张老师',
  sequenceNumber: '1',
  meetings: [
    CourseMeeting(
      dayOfWeek: DateTime.monday,
      startSection: 1,
      endSection: 2,
      weeks: [1, 2, 3],
      location: '江安 一教 A101',
    ),
    CourseMeeting(
      dayOfWeek: DateTime.wednesday,
      startSection: 3,
      endSection: 4,
      weeks: [1, 2],
      location: '江安 一教 A101',
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('结课日期取多段上课安排中最后一次课的日期', () {
    final start = DateTime(2026, 9, 7); // 周一
    final course = _course();
    expect(course.endDateFor(start), DateTime(2026, 9, 21)); // 第 3 周周一
    expect(course.endDateFor(null), isNull);
    expect(
      const ScheduledCourse(
        name: '手工课',
        teacher: '',
        sequenceNumber: '2',
        meetings: [
          CourseMeeting(
            dayOfWeek: DateTime.friday,
            startSection: 1,
            endSection: 2,
            weeks: [],
            location: '',
          ),
        ],
      ).endDateFor(start),
      isNull,
    );
  });

  test('结课当天仍显示，次日起（即使同一教学周）算已结课', () {
    final start = DateTime(2026, 9, 7);
    final course = _course();
    expect(course.hasEndedBy(DateTime(2026, 9, 21), start), isFalse);
    expect(course.hasEndedBy(DateTime(2026, 9, 22), start), isTrue);
    expect(course.hasEndedBy(DateTime(2026, 9, 22), null), isFalse);
  });

  test('provider 只在当前自动教学周隐藏已结课课程，历史周保持原样', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final provider = ScheduleProvider();
    await provider.load();
    await provider.setSemesterStartDate(DateTime(2026, 9, 7));
    final course = _course();
    // 2026-09-22 是第 3 周周二；课程最后一节课是 9/21 周一。
    expect(
      provider.shouldHideEndedCourse(
        course,
        now: DateTime(2026, 9, 22),
        viewingWeek: 3,
      ),
      isTrue,
    );
    // 结课当天不隐藏。
    expect(
      provider.shouldHideEndedCourse(
        course,
        now: DateTime(2026, 9, 21),
        viewingWeek: 3,
      ),
      isFalse,
    );
    // 查看历史周时保留该周课程。
    expect(
      provider.shouldHideEndedCourse(
        course,
        now: DateTime(2026, 9, 22),
        viewingWeek: 2,
      ),
      isFalse,
    );
    // 尚未结课不隐藏。
    expect(
      provider.shouldHideEndedCourse(
        course,
        now: DateTime(2026, 9, 14),
        viewingWeek: 2,
      ),
      isFalse,
    );
    provider.dispose();
  });
}
