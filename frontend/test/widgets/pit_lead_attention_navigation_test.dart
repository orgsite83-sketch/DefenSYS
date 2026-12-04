import 'package:defensys/l10n/app_localizations.dart';
import 'package:defensys/navigation/admin_route_paths.dart';
import 'package:defensys/navigation/app_router.dart';
import 'package:defensys/notifications/notifications_provider.dart';
import 'package:defensys/screens/web/faculty/faculty_dashboard.dart';
import 'package:defensys/services/auth_provider.dart';
import 'package:defensys/services/dashboard_provider.dart';
import 'package:defensys/services/network/authenticated_client.dart';
import 'package:defensys/services/student_teams_provider.dart';
import 'package:defensys/screens/web/admin/student_teams/student_teams_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_planner_client.dart';

class _LeadAuth extends AuthNotifier {
  @override
  AuthState build() => const AuthState(
    isRestoring: false,
    token: 'test-token',
    user: {'role': 'faculty', 'is_pit_lead': true, 'pit_lead_year': '1st Year'},
  );
}

class _Dashboard extends DashboardNotifier {
  _Dashboard() : super('faculty');
  @override
  DashboardState build() => DashboardState(
    data: const {
      'roles': {'pit_lead': true, 'pit_lead_year': '1st Year'},
      'pit_lead_year': '1st Year',
      'pit_lead_overview': {
        'action_items': [
          {
            'id': 'unassigned_students',
            'title': '64 students without teams',
            'target_section': 'cohort',
            'button_label': 'Form teams',
          },
          {
            'id': 'unassigned_instructors',
            'title': 'Assign section instructors',
            'target_section': 'pit_instructors',
            'button_label': 'Assign instructors',
          },
          {
            'id': 'missing_pit_events',
            'title': 'Configure a PIT event',
            'target_section': 'pit_events',
            'button_label': 'Configure event',
          },
        ],
      },
    },
  );
  @override
  Future<void> fetchDashboardData({bool silent = false}) async {}
}

class _Notifications extends NotificationsNotifier {
  _Notifications([super.workspace = 'faculty']);
  @override
  NotificationsState build() => const NotificationsState();
  @override
  Future<void> fetchNotifications({
    bool? unreadOnly,
    bool loadMore = false,
  }) async {}
}

class _Teams extends StudentTeamsNotifier {
  @override
  StudentTeamsState build() => const StudentTeamsState(
    level: '1st Year PIT',
    yearLevel: '1st Year',
    activeSemester: {'id': 1, 'display_name': '2nd Semester, A.Y. 2025-2026'},
  );
  @override
  Future<void> fetchTeams({
    String? historyIntake,
    String? historyPhase,
    String? historyStage,
    String? workspace,
    String? search,
    String? level,
    String? status,
    String? scope,
    String? yearLevel,
    String? section,
    String? eventName,
    bool clearEventName = false,
    bool clearYearLevel = false,
    String? successMessage,
  }) async {}
}

void main() {
  testWidgets(
    'production import route opens the established bulk-import interface from attention',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1500, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith(_LeadAuth.new),
          dashboardProvider('faculty').overrideWith(_Dashboard.new),
          notificationsProvider.overrideWith2(_Notifications.new),
          studentTeamsProvider.overrideWith(_Teams.new),
          authenticatedHttpClientProvider.overrideWithValue(
            FakePlannerClient(),
          ),
        ],
      );
      addTearDown(container.dispose);
      final router = GoRouter(
        initialLocation: FacultyRoutes.dashboard,
        routes: [
          ShellRoute(
            builder: (_, __, child) => FacultyDashboard(routeChild: child),
            routes: [
              GoRoute(
                path: FacultyRoutes.dashboard,
                builder: (_, __) =>
                    const FacultySectionContent(section: 'dashboard'),
              ),
              GoRoute(
                path: FacultyRoutes.studentTeams,
                builder: (_, __) => const Text('Team list'),
                routes: [teamCreationRoute()],
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Form teams'));
      await tester.tap(find.text('Form teams'));
      await tester.pumpAndSettle();
      expect(find.text('Bulk Import Student Teams'), findsOneWidget);
      expect(find.text('Upload Team Spreadsheets'), findsOneWidget);
      expect(find.text('Upload CSV / Excel'), findsNothing);
      final screen = tester.widget<StudentTeamsScreen>(
        find.byType(StudentTeamsScreen),
      );
      expect(screen.mode, TeamListMode.pitLead);
      expect(screen.initialBulkImport, isTrue);
      expect(screen.pitYearLevel, '1st Year');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'lead attention opens existing bulk import, instructor tab and event creation',
    (tester) async {
      tester.view.physicalSize = const Size(1500, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith(_LeadAuth.new),
          dashboardProvider('faculty').overrideWith(_Dashboard.new),
          notificationsProvider.overrideWith2(_Notifications.new),
          authenticatedHttpClientProvider.overrideWithValue(
            FakePlannerClient(),
          ),
        ],
      );
      addTearDown(container.dispose);
      final router = GoRouter(
        initialLocation: FacultyRoutes.dashboard,
        routes: [
          ShellRoute(
            builder: (_, __, child) => FacultyDashboard(routeChild: child),
            routes: [
              GoRoute(
                path: FacultyRoutes.dashboard,
                builder: (_, __) =>
                    const FacultySectionContent(section: 'dashboard'),
              ),
              GoRoute(
                path: '${FacultyRoutes.studentTeams}/creation',
                builder: (_, __) => const Text('Bulk import tool'),
              ),
              GoRoute(
                path: FacultyRoutes.cohort,
                builder: (_, __) => const Text('Instructor workspace'),
              ),
              GoRoute(
                path: FacultyRoutes.pitEvents,
                builder: (_, __) => const Text('Event workspace'),
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Sidebar badges count open attention items per section.
      expect(find.byTooltip('2 tasks need attention'), findsOneWidget);
      expect(find.byTooltip('1 task needs attention'), findsOneWidget);
      await tester.ensureVisible(find.text('Form teams'));
      await tester.tap(find.text('Form teams'));
      await tester.pumpAndSettle();
      expect(find.text('Bulk import tool'), findsOneWidget);
      var uri = GoRouterState.of(
        tester.element(find.text('Bulk import tool')),
      ).uri;
      expect(uri.path, '${FacultyRoutes.studentTeams}/creation');
      expect(uri.queryParameters['level'], '1st Year PIT');
      expect(uri.queryParameters['tab'], 'import');
      router.pop();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Assign instructors'));
      await tester.tap(find.text('Assign instructors'));
      await tester.pumpAndSettle();
      uri = router.routeInformationProvider.value.uri;
      expect(uri.path, FacultyRoutes.cohort);
      expect(uri.queryParameters['tab'], 'instructors');
      router.go(FacultyRoutes.dashboard);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Configure event'));
      await tester.tap(find.text('Configure event'));
      await tester.pumpAndSettle();
      uri = router.routeInformationProvider.value.uri;
      expect(uri.path, FacultyRoutes.pitEvents);
      expect(uri.queryParameters['action'], 'create');
      expect(tester.takeException(), isNull);
    },
  );
}
