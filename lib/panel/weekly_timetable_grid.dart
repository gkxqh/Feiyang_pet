import 'package:flutter/material.dart';

import '../fy/fy.dart';
import '../providers/schedule_provider.dart';
import '../schedule/academic_calendar.dart';
import '../schedule/course_timetable.dart';
import '../schedule/scheduled_course.dart';

/// 7 天 × 12 节课表网格：采用 Stack 跨行合并连堂课程，
/// 单节行高 44px 以便桌面端一屏看全 1–12 节，同时按课程名稳定分色。
class WeeklyTimetableGrid extends StatelessWidget {
  const WeeklyTimetableGrid({
    super.key,
    required this.schedule,
    this.activeSemester,
  });

  final ScheduleProvider schedule;
  final AcademicSemester? activeSemester;

  static const _coursePalette = <Color>[
    Color(0xFF3B82F6), // blue
    Color(0xFF10B981), // emerald
    Color(0xFFF59E0B), // amber
    Color(0xFF8B5CF6), // violet
    Color(0xFFEC4899), // pink
    Color(0xFF06B6D4), // cyan
  ];

  static Color colorForCourse(String name) {
    var hash = 0x811c9dc5;
    for (final unit in name.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return _coursePalette[hash % _coursePalette.length];
  }

  List<ScheduledCourse> _coursesForDay(int day) {
    final courses = schedule.courses
        .where((course) => schedule.meetingsFor(course, day).isNotEmpty)
        .toList();
    int firstSection(ScheduledCourse course) => schedule
        .meetingsFor(course, day)
        .map((meeting) => meeting.startSection)
        .reduce((a, b) => a < b ? a : b);
    courses.sort((a, b) => firstSection(a).compareTo(firstSection(b)));
    return courses;
  }

  @override
  Widget build(BuildContext context) {
    final colors = FyColors.of(context);
    const dayLabels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    const displayDays = [
      DateTime.sunday,
      DateTime.monday,
      DateTime.tuesday,
      DateTime.wednesday,
      DateTime.thursday,
      DateTime.friday,
      DateTime.saturday,
    ];
    const rowHeight = 44.0;
    const totalSections = 12;
    const gridHeight = rowHeight * totalSections;
    const headerHeight = 44.0;
    const sectionColWidth = 28.0;
    final now = DateTime.now();

    bool isTodayColumn(DateTime? date, int day) {
      if (date != null) {
        return date.year == now.year &&
            date.month == now.month &&
            date.day == now.day;
      }
      final autoWeek = schedule.automaticWeek;
      return autoWeek != null &&
          schedule.currentWeek == autoWeek &&
          day == now.weekday;
    }

    Widget buildDayColumn(int day) {
      final date = activeSemester?.dateForWeekDay(schedule.currentWeek, day);
      final isToday = isTodayColumn(date, day);
      final entries = <({ScheduledCourse course, CourseMeeting meeting})>[];
      for (final course in _coursesForDay(day)) {
        if (schedule.shouldHideEndedCourse(
          course,
          now: now,
          viewingWeek: schedule.currentWeek,
        )) {
          continue;
        }
        for (final meeting in schedule.meetingsFor(course, day)) {
          entries.add((course: course, meeting: meeting));
        }
      }
      entries.sort((a, b) {
        final byStart = a.meeting.startSection.compareTo(
          b.meeting.startSection,
        );
        if (byStart != 0) return byStart;
        return a.meeting.endSection.compareTo(b.meeting.endSection);
      });

      // 将相互连通的重叠课程归入同一重叠簇，按贪心分配不冲突的列号并统一列数。
      final positioned =
          <
            ({
              ScheduledCourse course,
              CourseMeeting meeting,
              int lane,
              int laneCount,
            })
          >[];
      var clusterStart = 0;
      while (clusterStart < entries.length) {
        var clusterEnd = clusterStart;
        var clusterMaxEnd = entries[clusterStart].meeting.endSection
            .clamp(
              entries[clusterStart].meeting.startSection.clamp(1, totalSections),
              totalSections,
            );
        while (clusterEnd + 1 < entries.length) {
          final nextStart = entries[clusterEnd + 1].meeting.startSection.clamp(
            1,
            totalSections,
          );
          if (nextStart <= clusterMaxEnd) {
            clusterEnd++;
            final nextEnd = entries[clusterEnd].meeting.endSection.clamp(
              nextStart,
              totalSections,
            );
            if (nextEnd > clusterMaxEnd) clusterMaxEnd = nextEnd;
          } else {
            break;
          }
        }

        final laneEndSections = <int>[];
        final assignedLanes = <int>[];
        for (var i = clusterStart; i <= clusterEnd; i++) {
          final start = entries[i].meeting.startSection.clamp(1, totalSections);
          final end = entries[i].meeting.endSection.clamp(start, totalSections);
          var lane = -1;
          for (var l = 0; l < laneEndSections.length; l++) {
            if (start > laneEndSections[l]) {
              lane = l;
              laneEndSections[l] = end;
              break;
            }
          }
          if (lane == -1) {
            lane = laneEndSections.length;
            laneEndSections.add(end);
          }
          assignedLanes.add(lane);
        }

        final laneCount = laneEndSections.length.clamp(1, 3);
        for (var i = clusterStart; i <= clusterEnd; i++) {
          positioned.add((
            course: entries[i].course,
            meeting: entries[i].meeting,
            lane: assignedLanes[i - clusterStart].clamp(0, laneCount - 1),
            laneCount: laneCount,
          ));
        }
        clusterStart = clusterEnd + 1;
      }

      return Expanded(
        child: Container(
          height: gridHeight,
          decoration: BoxDecoration(
            color: isToday ? colors.panel2.withValues(alpha: 0.45) : null,
            border: Border(left: BorderSide(color: colors.rule, width: 1)),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final colWidth = constraints.maxWidth;
              return Stack(
                children: [
                  for (var s = 1; s < totalSections; s++)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: s * rowHeight,
                      child: Divider(
                        height: 1,
                        thickness: 1,
                        color: colors.rule,
                      ),
                    ),
                  for (final item in positioned)
                    Builder(
                      builder: (context) {
                        final start = item.meeting.startSection.clamp(
                          1,
                          totalSections,
                        );
                        final end = item.meeting.endSection.clamp(
                          start,
                          totalSections,
                        );
                        final span = end - start + 1;
                        final laneWidth = colWidth / item.laneCount;
                        final courseColor = colorForCourse(item.course.name);
                        final showTeacher =
                            span >= 2 && item.course.teacher.isNotEmpty;
                        return Positioned(
                          top: (start - 1) * rowHeight + 2,
                          height: span * rowHeight - 4,
                          left: item.lane * laneWidth + 2,
                          width: (laneWidth - 4).clamp(16.0, double.infinity),
                          child: InkWell(
                            onTap: () => showCourseDetailsDialog(
                              context,
                              item.course,
                              item.meeting,
                            ),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: courseColor.withValues(
                                  alpha: Theme.of(context).brightness ==
                                          Brightness.dark
                                      ? 0.16
                                      : 0.11,
                                ),
                                border: Border(
                                  left: BorderSide(
                                    color: courseColor,
                                    width: 3,
                                  ),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.start,
                                children: [
                                  Text(
                                    item.course.name,
                                    maxLines: span >= 3
                                        ? 3
                                        : span >= 2
                                        ? 2
                                        : 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: FyType.text(
                                      12,
                                      weight: 600,
                                      color: colors.ink,
                                      height: 1.2,
                                    ),
                                  ),
                                  if (span >= 2 &&
                                      item.meeting.location.isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      item.meeting.location,
                                      maxLines: span >= 2 ? 2 : 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: FyType.mono(
                                        10,
                                        color: colors.ink2,
                                      ),
                                    ),
                                  ],
                                  if (showTeacher) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      item.course.teacher,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: FyType.mono(
                                        9.5,
                                        color: colors.dim,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                ],
              );
            },
          ),
        ),
      );
    }

    return FyPanel(
      padding: const EdgeInsets.all(6),
      child: Column(
        children: [
          Container(
            height: headerHeight,
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.rule, width: 1)),
            ),
            child: Row(
              children: [
                const SizedBox(width: sectionColWidth),
                for (final day in displayDays)
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final date = activeSemester?.dateForWeekDay(
                          schedule.currentWeek,
                          day,
                        );
                        final isToday = isTodayColumn(date, day);
                        final dayEvents = date == null
                            ? const <AcademicCalendarEvent>[]
                            : activeSemester!.eventsOn(date);
                        final badge = dayEvents.isEmpty
                            ? null
                            : dayEvents.first;
                        return Container(
                          decoration: BoxDecoration(
                            border: Border(
                              left: BorderSide(color: colors.rule, width: 1),
                            ),
                          ),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      dayLabels[day - 1],
                                      style: FyType.mono(
                                        11,
                                        weight: 600,
                                        color: isToday
                                            ? colors.accentInk
                                            : colors.ink2,
                                      ),
                                    ),
                                    if (badge != null) ...[
                                      const SizedBox(width: 4),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 3,
                                          vertical: 1,
                                        ),
                                        color: badge.isExam
                                            ? colors.warn.withValues(alpha: 0.2)
                                            : colors.accent.withValues(
                                                alpha: 0.16,
                                              ),
                                        child: Text(
                                          badge.shortLabel,
                                          style: FyType.mono(
                                            8,
                                            color: badge.isExam
                                                ? colors.warn
                                                : colors.accentInk,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                if (date != null) ...[
                                  const SizedBox(height: 1),
                                  Text(
                                    '${date.month}/${date.day}',
                                    style: FyType.mono(
                                      9,
                                      color: isToday
                                          ? colors.accentInk
                                          : colors.dim,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: sectionColWidth,
                height: gridHeight,
                child: Stack(
                  children: [
                    for (var s = 1; s < totalSections; s++)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: s * rowHeight,
                        child: Divider(
                          height: 1,
                          thickness: 1,
                          color: colors.rule,
                        ),
                      ),
                    for (var section = 1; section <= totalSections; section++)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: (section - 1) * rowHeight,
                        height: rowHeight,
                        child: Center(
                          child: Text(
                            '$section',
                            style: FyType.mono(10, color: colors.dim),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              for (final day in displayDays) buildDayColumn(day),
            ],
          ),
        ],
      ),
    );
  }
}

/// 弹出课程详情对话框，展示地点、教师、时间、周次与课序号。
Future<void> showCourseDetailsDialog(
  BuildContext context,
  ScheduledCourse course,
  CourseMeeting meeting,
) async {
  final colors = FyColors.of(context);
  const dayLabels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  final dayLabel = (meeting.dayOfWeek >= 1 && meeting.dayOfWeek <= 7)
      ? dayLabels[meeting.dayOfWeek - 1]
      : '周${meeting.dayOfWeek}';
  final timeRange = CampusCourseTimetable.formatSectionTimeRange(
    meeting.location,
    meeting.startSection,
    meeting.endSection,
  );
  final sectionLabel = meeting.startSection == meeting.endSection
      ? '第 ${meeting.startSection} 节'
      : '第 ${meeting.startSection}–${meeting.endSection} 节';
  final timeText = timeRange == null
      ? '$dayLabel $sectionLabel'
      : '$dayLabel $sectionLabel（$timeRange）';

  Widget detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: FyMono(label, size: 11, color: colors.dim),
          ),
          Expanded(
            child: Text(
              value,
              style: FyType.text(13, color: colors.ink, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  final still = MediaQuery.disableAnimationsOf(context);
  final courseColor = WeeklyTimetableGrid.colorForCourse(course.name);
  await Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: true,
      barrierLabel: '关闭',
      barrierColor: colors.scrim,
      transitionDuration: still ? Duration.zero : Fy.dialogIn,
      reverseTransitionDuration: still ? Duration.zero : Fy.dialogOut,
      pageBuilder: (dialogContext, _, __) => Center(
        child: Padding(
          padding: const EdgeInsets.all(Fy.pagePad),
          child: Material(
            type: MaterialType.transparency,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                decoration: BoxDecoration(
                  color: colors.panel,
                  border: Border(
                    top: BorderSide(color: colors.rule),
                    right: BorderSide(color: colors.rule),
                    bottom: BorderSide(color: colors.rule),
                    left: BorderSide(color: courseColor, width: 3),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const FyEyebrow('course detail', slash: true),
                    const SizedBox(height: 4),
                    Text(
                      course.name,
                      style: FyType.disp(
                        18,
                        weight: 700,
                        color: colors.ink,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 14),
                    detailRow(
                      '地点',
                      meeting.location.isEmpty ? '未填写' : meeting.location,
                    ),
                    detailRow(
                      '教师',
                      course.teacher.isEmpty ? '未填写' : course.teacher,
                    ),
                    detailRow('时间', timeText),
                    detailRow('周次', _formatWeeks(meeting.weeks)),
                    if (course.sequenceNumber.isNotEmpty)
                      detailRow('课序号', course.sequenceNumber),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FyButton(
                        '关闭',
                        kind: FyButtonKind.ghost,
                        onPressed: () => Navigator.of(dialogContext).pop(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      transitionsBuilder: (context, animation, _, child) {
        final t = animation.status == AnimationStatus.reverse
            ? Fy.mech.flipped.transform(animation.value)
            : Fy.mech.transform(animation.value);
        return ClipRect(
          clipper: FyFractionClipper(t, axis: Axis.vertical),
          child: child,
        );
      },
    ),
  );
}

String _formatWeeks(List<int> rawWeeks) {
  if (rawWeeks.isEmpty) return '未指定';
  final sorted = rawWeeks.toSet().toList()..sort();
  final parts = <String>[];
  var start = sorted.first;
  var prev = sorted.first;
  for (var i = 1; i < sorted.length; i++) {
    final w = sorted[i];
    if (w == prev + 1) {
      prev = w;
      continue;
    }
    parts.add(start == prev ? '$start' : '$start–$prev');
    start = w;
    prev = w;
  }
  parts.add(start == prev ? '$start' : '$start–$prev');
  return '第 ${parts.join('、')} 周';
}
