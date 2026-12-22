import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:feiyang_pet/fy/fy_colors.dart';
import 'package:feiyang_pet/fy/fy_theme.dart';
import 'package:feiyang_pet/panel/panel_view.dart';
import 'package:feiyang_pet/plugins/plugin_registry.dart';
import 'package:feiyang_pet/providers/config_provider.dart';
import 'package:feiyang_pet/providers/focus_provider.dart';
import 'package:feiyang_pet/providers/schedule_provider.dart';
import 'package:feiyang_pet/schedule/scheduled_course.dart';

void main() {
  testWidgets(
    'shows the selected week in a seven-day, twelve-section grid and switches weeks with arrow keys',
    (tester) async {
      tester.view.physicalSize = const Size(1040, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
      final focus = FocusProvider();
      final config = ConfigProvider();
      final schedule = ScheduleProvider();
      final plugins = PluginService();
      addTearDown(focus.dispose);
      addTearDown(config.dispose);
      addTearDown(schedule.dispose);
      addTearDown(plugins.dispose);

      await schedule.saveCourses([
        const ScheduledCourse(
          name: '离散数学',
          teacher: '周老师',
          sequenceNumber: '01',
          meetings: [
            CourseMeeting(
              dayOfWeek: DateTime.monday,
              startSection: 1,
              endSection: 2,
              weeks: [1],
              location: '江安校区一教',
            ),
          ],
        ),
        const ScheduledCourse(
          name: '大学英语',
          teacher: '李老师',
          sequenceNumber: '02',
          meetings: [
            CourseMeeting(
              dayOfWeek: DateTime.monday,
              startSection: 1,
              endSection: 1,
              weeks: [1],
              location: '江安校区二教',
            ),
          ],
        ),
        const ScheduledCourse(
          name: '仅第二周',
          teacher: '王老师',
          sequenceNumber: '03',
          meetings: [
            CourseMeeting(
              dayOfWeek: DateTime.tuesday,
              startSection: 3,
              endSection: 4,
              weeks: [2],
              location: '望江校区',
            ),
          ],
        ),
      ]);
      // 固定为第 1 周，并把开学日期放在下周：避免测试课程（仅第 1 周周一）在当天不是周一时
      // 被“已结课隐藏”规则隐藏，同时避免被内置校历自动切到当前教学周。
      await schedule.setSemesterStartDate(
        DateTime.now().add(const Duration(days: 7)),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: focus),
            ChangeNotifierProvider.value(value: config),
            ChangeNotifierProvider.value(value: schedule),
            ChangeNotifierProvider<PluginService>.value(value: plugins),
          ],
          child: MaterialApp(
            theme: FyTheme.dark(),
            home: PanelView(
              autostart: false,
              onToggleAutostart: (_) {},
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 课表默认处于首位（Tab 0），桌面端一屏完整展示 1-12 节，且周日位于周一左侧。
      expect(find.text('周一'), findsOneWidget);
      expect(find.text('周日'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('周日')).dx,
        lessThan(tester.getTopLeft(find.text('周一')).dx),
      );
      expect(find.text('12'), findsOneWidget);
      expect(find.text('离散数学'), findsOneWidget);
      expect(find.text('大学英语'), findsOneWidget);
      expect(find.text('仅第二周'), findsNothing);

      const dayLabels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
      final todayLabel = dayLabels[DateTime.now().weekday - 1];
      final accentInk = FyColors.of(
        tester.element(find.text(todayLabel)),
      ).accentInk;
      // 测试里第 1 周不是当前教学周（内置校历会给出对应日期），因此不应标红今天所在的星期几。
      final week1TodayColor = tester
          .widget<Text>(find.text(todayLabel))
          .style
          ?.color;
      expect(week1TodayColor, isNot(equals(accentInk)));

      // 按右方向键切换到第 2 周：非本周同样不应标红当前星期几。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(schedule.currentWeek, 2);
      expect(find.text('仅第二周'), findsOneWidget);
      expect(find.text('离散数学'), findsNothing);
      final week2TodayColor = tester
          .widget<Text>(find.text(todayLabel))
          .style
          ?.color;
      expect(week2TodayColor, isNot(equals(accentInk)));

      // 按左方向键切回第 1 周。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(schedule.currentWeek, 1);
      expect(find.text('离散数学'), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );
}
