class ScheduledCourse {
  const ScheduledCourse({
    required this.name,
    required this.teacher,
    required this.sequenceNumber,
    required this.meetings,
  });

  final String name;
  final String teacher;
  final String sequenceNumber;
  final List<CourseMeeting> meetings;

  /// 本学期最后一节课的日期（按每个上课安排的最后一个教学周 + 星期推算）。
  /// 尚未设置开学日期、或课程没有教学周时返回 null（无法判断结课）。
  DateTime? endDateFor(DateTime? semesterStartDate) {
    if (semesterStartDate == null) return null;
    final start = DateTime.utc(
      semesterStartDate.year,
      semesterStartDate.month,
      semesterStartDate.day,
    );
    final sunday = start.subtract(Duration(days: start.weekday % 7));
    DateTime? last;
    for (final meeting in meetings) {
      if (meeting.weeks.isEmpty) continue;
      final lastWeek = meeting.weeks.reduce((a, b) => a > b ? a : b);
      final date = sunday.add(
        Duration(days: (lastWeek - 1) * 7 + (meeting.dayOfWeek % 7)),
      );
      if (last == null || date.isAfter(last)) last = date;
    }
    if (last == null) return null;
    return DateTime(last.year, last.month, last.day);
  }

  /// [date] 当天是否已经过了本课程最后一节课（结课当天仍算未结课）。
  bool hasEndedBy(DateTime date, DateTime? semesterStartDate) {
    final end = endDateFor(semesterStartDate);
    if (end == null) return false;
    final today = DateTime.utc(date.year, date.month, date.day);
    return today.isAfter(DateTime.utc(end.year, end.month, end.day));
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'teacher': teacher,
    'sequenceNumber': sequenceNumber,
    'meetings': meetings.map((meeting) => meeting.toJson()).toList(),
  };

  factory ScheduledCourse.fromJson(Map<String, Object?> json) =>
      ScheduledCourse(
        name: json['name']! as String,
        teacher: json['teacher']! as String,
        sequenceNumber: json['sequenceNumber']! as String,
        meetings: (json['meetings']! as List<Object?>)
            .map(
              (meeting) =>
                  CourseMeeting.fromJson(meeting! as Map<String, Object?>),
            )
            .toList(),
      );
}

class CourseMeeting {
  const CourseMeeting({
    required this.dayOfWeek,
    required this.startSection,
    required this.endSection,
    required this.weeks,
    required this.location,
  });

  final int dayOfWeek;
  final int startSection;
  final int endSection;
  final List<int> weeks;
  final String location;

  Map<String, Object?> toJson() => {
    'dayOfWeek': dayOfWeek,
    'startSection': startSection,
    'endSection': endSection,
    'weeks': weeks,
    'location': location,
  };

  factory CourseMeeting.fromJson(Map<String, Object?> json) => CourseMeeting(
    dayOfWeek: json['dayOfWeek']! as int,
    startSection: json['startSection']! as int,
    endSection: json['endSection']! as int,
    weeks: (json['weeks']! as List<Object?>).cast<int>(),
    location: json['location']! as String,
  );
}
