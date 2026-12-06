import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import 'package:pdfrx/pdfrx.dart';

import 'notifications.dart';
import 'screens/auth_screen.dart';
import 'screens/history_screen.dart';
import 'screens/home_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/subjects_screen.dart';
import 'common.dart';
import 'store.dart';
import 'updater.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Intl.defaultLocale = 'cs_CZ';
  await initializeDateFormatting('cs_CZ');
  store = await AppStore.load();
  try {
    await pdfrxFlutterInitialize();
  } catch (e) {
    debugPrint('PDF knihovna: $e');
  }
  runApp(const MaturitorApp());
  // na pozadí: notifikace a synchronizace, pak jedno naplánování připomínek
  Future.wait([Reminders.init(), store.syncNow()])
      .then((_) => Reminders.reschedule(store));
}

class MaturitorApp extends StatelessWidget {
  const MaturitorApp({super.key});

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
          colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF4F46E5), brightness: b),
          useMaterial3: true,
        );
    return MaterialApp(
      title: 'Maturitor',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      locale: const Locale('cs', 'CZ'),
      supportedLocales: const [Locale('cs', 'CZ')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      // bez přihlášení (a mimo režim bez účtu) jen obrazovka přihlášení
      home: ListenableBuilder(
        listenable: store,
        builder: (_, _) =>
            store.canUseApp ? const RootShell() : const AuthScreen(),
      ),
    );
  }
}

class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> with WidgetsBindingObserver {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // nová verze na GitHubu → nabídnout aktualizaci
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) autoCheckForUpdate(context);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      store.syncNow();
      autoCheckForUpdate(context);
      setState(() {}); // přepočítat "dnes"
    }
  }

  static const _dest = [
    (Icons.today_outlined, Icons.today, 'Dnes'),
    (Icons.menu_book_outlined, Icons.menu_book, 'Předměty'),
    (Icons.insights_outlined, Icons.insights, 'Historie'),
    (Icons.settings_outlined, Icons.settings, 'Nastavení'),
  ];

  void goTo(int i) => setState(() => _tab = i);

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomeScreen(onGoTo: goTo),
      const SubjectsScreen(),
      const HistoryScreen(),
      const SettingsScreen(),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final body = ListenableBuilder(
      listenable: store,
      builder: (_, _) => pages[_tab],
    );
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _tab,
            onDestinationSelected: goTo,
            labelType: NavigationRailLabelType.all,
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Icon(Icons.school,
                  size: 36, color: Theme.of(context).colorScheme.primary),
            ),
            destinations: [
              for (final d in _dest)
                NavigationRailDestination(
                    icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: Text(d.$3)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: goTo,
        destinations: [
          for (final d in _dest)
            NavigationDestination(
                icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3),
        ],
      ),
    );
  }
}

