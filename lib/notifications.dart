import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:material_ui/material_ui.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'planner.dart';
import 'store.dart';

/// Denní připomínky. Plánujeme jednorázové notifikace na 14 dní dopředu,
/// aby šlo dnešní večerní "popohnání" zrušit, když je plán splněný.
class Reminders {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  static bool get supported => Platform.isAndroid || Platform.isWindows;

  static Future<void> init() async {
    if (!supported || _ready) return;
    try {
      tzdata.initializeTimeZones();
      try {
        final info = await FlutterTimezone.getLocalTimezone();
        tz.setLocalLocation(tz.getLocation(info.identifier));
      } catch (_) {
        tz.setLocalLocation(tz.getLocation('Europe/Prague'));
      }
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          windows: WindowsInitializationSettings(
            appName: 'Maturitor',
            appUserModelId: 'Maturitor.Maturitor.App.1',
            guid: '6f1c2a8e-3b7d-4c5e-9a10-2d4b8e7f1c33',
          ),
        ),
      );
      if (Platform.isAndroid) {
        await _plugin
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
      }
      _ready = true;
    } catch (e) {
      debugPrint('Notifikace nejsou dostupné: $e');
    }
  }

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'daily_study',
      'Denní učení',
      channelDescription: 'Připomínky denního učení na maturitu',
      importance: Importance.high,
      priority: Priority.high,
    ),
    windows: WindowsNotificationDetails(),
  );

  static Future<void> reschedule(AppStore store) async {
    if (!_ready) return;
    try {
      await _plugin.cancelAll();
      final s = store.settings;
      if (!s.remindersEnabled) return;
      final planner = Planner(store);
      final now = tz.TZDateTime.now(tz.local);
      final dte = planner.daysToExam;
      for (var i = 0; i < 14; i++) {
        if (dte != null && i > dte) break;
        final day = DateTime(now.year, now.month, now.day + i);
        final main = tz.TZDateTime(
            tz.local, day.year, day.month, day.day, s.reminderHour, s.reminderMinute);
        final todayDone = i == 0 && planner.todayDone;
        final daysLeft = dte == null ? '' : ' Do maturity zbývá ${dte - i} dní.';
        if (main.isAfter(now) && !todayDone) {
          await _plugin.zonedSchedule(
            id: 1000 + i,
            title: 'Čas na maturitu 📚',
            body:
                'Dnešní plán: ${s.minutesPerSubject} min na každý předmět.$daysLeft',
            scheduledDate: main,
            notificationDetails: _details,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          );
        }
        final evening = tz.TZDateTime(tz.local, day.year, day.month, day.day, 20, 30);
        if (s.eveningNag && evening.isAfter(now) && !todayDone &&
            evening.isAfter(main)) {
          await _plugin.zonedSchedule(
            id: 2000 + i,
            title: 'Ještě máš dnešní učení před sebou ⏰',
            body: 'Nepřeruš sérii – stačí pár minut na každý předmět.',
            scheduledDate: evening,
            notificationDetails: _details,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          );
        }
      }
      // písemná práce z angličtiny: 3× do maturity
      final dates = planner.writingDates;
      for (var k = 0; k < dates.length; k++) {
        final d = dates[k];
        final when = tz.TZDateTime(
            tz.local, d.year, d.month, d.day, s.reminderHour, s.reminderMinute);
        if (!when.isAfter(now)) continue;
        await _plugin.zonedSchedule(
          id: 3000 + k,
          title: 'Vyzkoušej si písemnou práci z angličtiny ✍️',
          body: '${k + 1}. ze 3 termínů do maturity. Zadání najdeš v Angličtině → Písemná práce.',
          scheduledDate: when,
          notificationDetails: _details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      }
    } catch (e) {
      debugPrint('Plánování notifikací selhalo: $e');
    }
  }
}
