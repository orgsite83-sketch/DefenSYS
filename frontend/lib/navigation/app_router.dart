import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../screens/app/panelist_dashboard.dart';
import '../notifications/notification_request_screen.dart';
import '../notifications/minutes_notification_route.dart';
import '../screens/web/shared/team_deliverables/team_deliverables_screen.dart';
import '../screens/web/admin/student_teams/team_creation_page.dart';
import '../screens/web/faculty/team_roster_screen.dart';
import '../screens/web/admin/student_teams/student_teams_screen.dart';
import '../screens/app/documenter_dashboard.dart';
import '../screens/web/faculty/documenter/minutes_form_screen.dart';
import '../screens/app/student_dashboard.dart';
import '../screens/app/app_settings_screen.dart';
import '../screens/app/web_workspace_only_screen.dart';
import '../screens/login_screen.dart';
import '../screens/guest/guest_evaluation_entry.dart';
import '../screens/password_reset_confirm_screen.dart';
import '../screens/app/student/profile_edit_screen.dart';
import '../screens/terms_agreement_screen.dart';
import '../screens/web/admin/admin_shell.dart';
import '../screens/web/faculty/faculty_dashboard.dart';
import '../services/app_navigator.dart';
import '../services/auth_provider.dart';
import 'admin_route_paths.dart';
import 'admin_attention_context.dart';
import 'panelist_routes.dart';
import 'route_pages.dart';
import 'workspace_access.dart';
import 'workspace_preference.dart';
import 'library_navigation.dart';
import '../screens/app/student/repository_tab.dart';

class RouterRefreshNotifier extends ChangeNotifier {
  RouterRefreshNotifier(this._ref) {
    _ref.listen(authProvider, (_, __) => notifyListeners());
    _ref.listen(workspacePreferenceProvider, (_, __) => notifyListeners());
  }

  final Ref _ref;
}

final routerRefreshProvider = Provider<RouterRefreshNotifier>((ref) {
  final notifier = RouterRefreshNotifier(ref);
  ref.onDispose(notifier.dispose);
  return notifier;
});

final appRouterProvider = Provider<GoRouter>((ref) {
  if (kIsWeb) {
    GoRouter.optionURLReflectsImperativeAPIs = true;
  }
  final refresh = ref.watch(routerRefreshProvider);

  String? redirect(BuildContext context, GoRouterState state) {
    final auth = ref.read(authProvider);
    if (auth.isRestoring) return null;

    final location = state.uri.path;
    final onLogin = location == AppRoutes.login;
    final isPasswordReset = location.startsWith('/password-reset/confirm');
    final onGuestEntry = location == AppRoutes.guestEntry;
    if (auth.token == null || auth.user == null) {
      if (location.startsWith('/guest/')) {
        return onGuestEntry ? null : AppRoutes.guestEntry;
      }
      return (onLogin || isPasswordReset) ? null : AppRoutes.login;
    }

    if (auth.requiresTerms &&
        auth.user!['role'] != 'guest_panelist' &&
        location != AppRoutes.terms &&
        !onGuestEntry) {
      return AppRoutes.terms;
    }
    // Browser history can revisit the agreement after acceptance. Route through
    // the normal landing flow so saved workspace preferences still apply.
    if (location == AppRoutes.terms && !auth.requiresTerms) {
      return '/';
    }
    // An invitation link must open its own code even when this browser already
    // has a guest session for another stage/event. Other guest routes remain
    // confined to the evaluation workspace.
    if (onGuestEntry &&
        (state.uri.queryParameters['code']?.trim().isNotEmpty ?? false)) {
      return null;
    }
    if ((location == AppRoutes.login || location == '/') &&
        (WorkspaceAccess.hasStaffWorkspace(auth.user!) ||
            WorkspaceAccess.canEvaluate(auth.user!) ||
            WorkspaceAccess.canDocument(auth.user!)) &&
        ref.read(workspacePreferenceProvider).isLoading) {
      return null;
    }
    final preference = ref.read(workspacePreferenceProvider);
    return WorkspaceAccess.redirect(
      auth.user!,
      state.uri.toString(),
      viewportWidth: preference.isLoading
          ? null
          : MediaQuery.sizeOf(context).width,
      preferredWorkspace: preference.value,
    );
  }

  final router = GoRouter(
    extraCodec: LibraryPageCodec(),
    navigatorKey: rootNavigatorKey,
    refreshListenable: refresh,
    redirect: redirect,
    initialLocation: AppRoutes.login,
    routes: [
      GoRoute(
        path: AppRoutes.guestEntry,
        builder: (context, state) => GuestEvaluationEntry(
          initialCode: state.uri.queryParameters['code'],
        ),
      ),
      GoRoute(
        path: AppRoutes.guestDefenses,
        builder: (_, __) => Consumer(
          builder: (context, ref, child) {
            final auth = ref.watch(authProvider);
            if (auth.isRestoring) {
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            }
            if (auth.user?['role'] != 'guest_panelist' || auth.token == null) {
              return const SizedBox.shrink();
            }
            return PanelistDashboard(userData: auth.user);
          },
        ),
      ),
      GoRoute(
        path: '/',
        builder: (_, __) =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
      GoRoute(
        path: AppRoutes.login,
        builder: (context, state) {
          final auth = ref.read(authProvider);
          return LoginScreen(sessionMessage: auth.sessionExpiredMessage);
        },
      ),
      GoRoute(
        path: AppRoutes.passwordResetConfirm,
        builder: (context, state) {
          final uid = state.pathParameters['uid']!;
          final token = state.pathParameters['token']!;
          return ConfirmPasswordResetScreen(uid: uid, token: token);
        },
      ),
      GoRoute(
        path: AppRoutes.terms,
        builder: (context, state) {
          final extra = state.extra;
          var role = 'Student';
          Map<String, dynamic>? userData;
          if (extra is Map) {
            role = extra['role']?.toString() ?? role;
            final rawUser = extra['userData'];
            if (rawUser is Map<String, dynamic>) {
              userData = rawUser;
            } else if (rawUser is Map) {
              userData = Map<String, dynamic>.from(rawUser);
            }
          }
          userData ??= ref.read(authProvider).user;
          return TermsAgreementScreen(role: role, userData: userData);
        },
      ),
      ShellRoute(
        builder: (context, state, child) {
          return Consumer(
            builder: (context, ref, _) {
              final auth = ref.watch(authProvider);
              if (auth.isRestoring) {
                return const Scaffold(
                  body: Center(child: CircularProgressIndicator()),
                );
              }
              if (auth.user?['role'] != 'student' || auth.token == null) {
                return const SizedBox.shrink();
              }
              return StudentDashboard(
                key: const ValueKey('student-workspace'),
                userData: auth.user,
                routedLibrary: child,
                initialTab: state.uri.path.startsWith(studentLibraryPath)
                    ? 'library'
                    : state.uri.queryParameters['tab'],
                initialStage: state.uri.queryParameters['stage'],
                openDeliverables:
                    state.uri.queryParameters['subtab'] == 'deliverables',
              );
            },
          );
        },
        routes: [
          GoRoute(
            path: AppRoutes.student,
            builder: (_, __) => const SizedBox.shrink(),
            routes: [
              GoRoute(
                path: 'library',
                builder: (_, __) => const RepositoryTab(routed: true),
                routes: [
                  for (final page in ['reader', 'image', 'file'])
                    GoRoute(
                      path: page,
                      parentNavigatorKey: rootNavigatorKey,
                      redirect: (_, state) => state.extra is LibraryPage
                          ? null
                          : studentLibraryPath,
                      builder: (context, state) =>
                          (state.extra as LibraryPage).builder(context),
                    ),
                  GoRoute(
                    path: ':page',
                    redirect: (_, state) =>
                        state.extra is LibraryPage ? null : studentLibraryPath,
                    builder: (context, state) =>
                        (state.extra as LibraryPage).builder(context),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: AppRoutes.panelist,
        builder: (context, state) {
          return Consumer(
            builder: (context, ref, child) {
              final auth = ref.watch(authProvider);
              if (auth.isRestoring) {
                return const Scaffold(
                  body: Center(child: CircularProgressIndicator()),
                );
              }
              if (auth.user == null ||
                  auth.token == null ||
                  !WorkspaceAccess.canEvaluate(auth.user!)) {
                return const SizedBox.shrink();
              }
              return PanelistDashboard(userData: auth.user);
            },
          );
        },
      ),
      GoRoute(
        path: AppRoutes.settings,
        builder: (_, __) => const AppSettingsScreen(),
      ),
      GoRoute(
        path: AppRoutes.documenter,
        builder: (_, __) => const DocumenterDashboard(),
        routes: [
          GoRoute(
            path: 'minutes/:scheduleId',
            builder: (context, state) {
              final id = int.tryParse(state.pathParameters['scheduleId'] ?? '');
              if (id == null) {
                return const Scaffold(
                  body: Center(child: Text('Invalid defense.')),
                );
              }
              return MinutesFormScreen(
                scheduleId: id,
                isReDemo: state.uri.queryParameters['activity'] == 're_demo',
                onBack: () => context.go(AppRoutes.documenter),
              );
            },
          ),
        ],
      ),
      GoRoute(
        path: AppRoutes.webWorkspaceOnly,
        builder: (_, __) => const WebWorkspaceOnlyScreen(),
      ),
      ..._adminRoutes(),
      ..._facultyRoutes(),
    ],
  );

  router.routerDelegate.addListener(() {
    final location = router.routerDelegate.currentConfiguration.uri.path;
    final routeSection = AdminRoutes.sectionForLocation(location);
    if (routeSection != null) {
      final current = ref.read(activeAdminSectionProvider);
      if (routeSection != current) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final currentNow = ref.read(activeAdminSectionProvider);
          if (routeSection != currentNow) {
            ref
                .read(activeAdminSectionProvider.notifier)
                .setSection(routeSection);
          }
        });
      }
    }
  });

  return router;
});

String homeRouteForUser(Map<String, dynamic> user) =>
    WorkspaceAccess.home(user);

/// Mobile/web post-auth navigation via go_router.
Future<void> navigateToHomeAfterAuthWithRouter(
  BuildContext context, {
  required String role,
  required Map<String, dynamic> userData,
}) async {
  // Terms gate handled by caller; this only routes to home.
  if (!context.mounted) return;
  context.go('/');
}

String? _redirectAdminParentOnly(GoRouterState state) {
  final path = state.uri.path;
  if (path == '/admin' || path == '/admin/') {
    return AdminRoutes.overview;
  }
  return null;
}

String? _redirectFacultyParentOnly(GoRouterState state) {
  final path = state.uri.path;
  if (path == '/faculty' || path == '/faculty/') {
    return FacultyRoutes.dashboard;
  }
  return null;
}

List<RouteBase> _adminRoutes() {
  return [
    GoRoute(
      path: '/admin',
      redirect: (_, state) => _redirectAdminParentOnly(state),
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (context, state, shell) =>
              AdminShell(userData: _routeUser(context), navigationShell: shell),
          branches: _adminSectionRoutes()
              .map(
                (route) => StatefulShellBranch(
                  initialLocation: '/admin/${route.path}',
                  routes: [
                    route,
                    if (route.path == 'defense-board')
                      GoRoute(
                        path: 'defense-board/import',
                        pageBuilder: _adminSectionPage,
                      ),
                  ],
                ),
              )
              .toList(),
        ),
      ],
    ),
  ];
}

Map<String, dynamic>? _routeUser(BuildContext context) =>
    ProviderScope.containerOf(context, listen: false).read(authProvider).user;

List<GoRoute> _notificationActionRoutes(String workspace) => [
  GoRoute(
    path: 'requests/panelist/:requestId',
    redirect: (_, state) {
      final id = state.pathParameters['requestId']!;
      return workspace == 'admin'
          ? '/admin/users?tab=faculty&view=panelists&section=requests&request=$id'
          : PanelistRoutes.directory(
              admin: false,
              section: 'requests',
              requestId: int.tryParse(id),
            );
    },
  ),
  GoRoute(
    path: 'requests/external/:requestId',
    builder: (context, state) => NotificationRequestScreen(
      key: ValueKey(state.uri.path),
      kind: 'external',
      requestId: int.parse(state.pathParameters['requestId']!),
      onBack: () => context.go('/$workspace/defense-board'),
    ),
  ),
  legacyMinutesNotificationRoute(workspace),
];

List<GoRoute> _adminSectionRoutes() {
  return [
    GoRoute(path: 'overview', pageBuilder: _adminSectionPage),
    GoRoute(
      path: 'profile',
      pageBuilder: (_, __) => const NoTransitionPage(child: ProfileScreen()),
    ),
    GoRoute(
      path: 'academic-periods',
      pageBuilder: _adminSectionPage,
      routes: [
        GoRoute(
          path: ':semesterId',
          builder: (_, state) {
            final id = int.tryParse(state.pathParameters['semesterId'] ?? '');
            return AdminSemesterDetailRoute(semesterId: id);
          },
        ),
      ],
    ),
    GoRoute(path: 'users', pageBuilder: _adminSectionPage),
    GoRoute(
      path: 'student-teams',
      pageBuilder: _adminSectionPage,
      routes: [
        teamCreationRoute(),
        _teamRosterRoute(),
        GoRoute(
          path: ':teamId',
          builder: (_, state) {
            final id = int.parse(state.pathParameters['teamId']!);
            return AdminTeamDetailRoute(
              key: ValueKey('team-detail-$id'),
              teamId: id,
              initialDeliverableStage: state.uri.queryParameters['stage'],
              initialTab: state.uri.queryParameters['tab'],
              initialEvent: state.uri.queryParameters['event_name'],
            );
          },
        ),
      ],
    ),
    GoRoute(path: 'student-records', pageBuilder: _adminSectionPage),
    GoRoute(
      path: 'grade-center',
      pageBuilder: _adminSectionPage,
      routes: [
        GoRoute(
          path: 'pending',
          builder: (_, _) => const GradeMasterlistPendingRoute(),
        ),
        GoRoute(
          path: 'grades/:gradeId',
          builder: (_, state) {
            final id = int.parse(state.pathParameters['gradeId']!);
            return AdminGradeTeamDetailRoute(gradeId: id);
          },
        ),
        GoRoute(
          path: 'events/:groupKey',
          builder: (_, state) {
            final key = state.pathParameters['groupKey']!;
            return AdminGradeEventTeamsRoute(groupKey: key);
          },
        ),
      ],
    ),
    GoRoute(
      path: 'rubrics',
      pageBuilder: _adminSectionPage,
      routes: [
        GoRoute(
          path: ':rubricId/edit',
          builder: (_, state) {
            final id = state.pathParameters['rubricId']!;
            return AdminRubricEditorRoute(rubricIdParam: id);
          },
        ),
      ],
    ),
    GoRoute(path: 'project-archive', pageBuilder: _adminSectionPage),
    GoRoute(path: 'repository-audit', pageBuilder: _adminSectionPage),
    GoRoute(path: 'curriculum-analytics', pageBuilder: _adminSectionPage),
    GoRoute(path: 'audit-compliance', pageBuilder: _adminSectionPage),
    GoRoute(path: 'defense-scheduler', pageBuilder: _adminSectionPage),
    GoRoute(
      path: 'defense-board',
      pageBuilder: _adminSectionPage,
      routes: _notificationActionRoutes('admin'),
    ),
    GoRoute(
      path: 'defense-stages',
      pageBuilder: _adminSectionPage,
      routes: [
        GoRoute(
          path: ':stageId/edit',
          builder: (_, state) {
            final id = int.parse(state.pathParameters['stageId']!);
            final tab =
                int.tryParse(state.uri.queryParameters['tab'] ?? '') ?? 0;
            return AdminDefenseStageEditorRoute(stageId: id, initialTab: tab);
          },
        ),
      ],
    ),
  ];
}

List<RouteBase> _facultyRoutes() {
  return [
    GoRoute(
      path: '/faculty',
      redirect: (_, state) => _redirectFacultyParentOnly(state),
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (context, state, shell) => FacultyDashboard(
            userData: _routeUser(context),
            navigationShell: shell,
          ),
          branches: _facultySectionRoutes()
              .map(
                (route) => StatefulShellBranch(
                  initialLocation: '/faculty/${route.path}',
                  routes: [
                    route,
                    if (route.path == 'defense-board')
                      GoRoute(
                        path: 'defense-board/import',
                        pageBuilder: _facultySectionPage,
                      ),
                  ],
                ),
              )
              .toList(),
        ),
      ],
    ),
  ];
}

List<GoRoute> _facultySectionRoutes() {
  return [
    GoRoute(path: 'dashboard', pageBuilder: _facultySectionPage),
    GoRoute(path: 'documenter-records', pageBuilder: _facultySectionPage),
    GoRoute(
      path: 'profile',
      pageBuilder: (_, __) =>
          const NoTransitionPage(child: ProfileScreen(showAppBar: false)),
    ),
    GoRoute(
      path: 'cohort',
      pageBuilder: _facultySectionPage,
      routes: [
        GoRoute(
          path: ':sectionName',
          builder: (_, state) {
            final sectionName = state.pathParameters['sectionName']!;
            return PitLeadCohortSectionDetailRoute(sectionName: sectionName);
          },
        ),
      ],
    ),
    GoRoute(path: 'pit-student-import', pageBuilder: _facultySectionPage),
    GoRoute(
      path: 'student-teams',
      pageBuilder: _facultySectionPage,
      routes: [
        teamCreationRoute(),
        _teamRosterRoute(),
        GoRoute(
          path: ':teamId',
          builder: (_, state) {
            final id = int.parse(state.pathParameters['teamId']!);
            return AdminTeamDetailRoute(
              key: ValueKey('team-detail-$id'),
              teamId: id,
              pitLeadMode: true,
              initialTab: state.uri.queryParameters['tab'],
              initialDeliverableStage: state.uri.queryParameters['stage'],
              initialEvent: state.uri.queryParameters['event_name'],
            );
          },
        ),
      ],
    ),
    GoRoute(path: 'pit-instructors', pageBuilder: _facultySectionPage),
    GoRoute(path: 'defense-scheduler', pageBuilder: _facultySectionPage),
    GoRoute(
      path: 'defense-board',
      pageBuilder: _facultySectionPage,
      redirect: (context, state) {
        final id = int.tryParse(
          state.uri.queryParameters['panelistRequest'] ?? '',
        );
        if (id == null ||
            id < 1 ||
            _routeUser(context)?['is_pit_lead'] != true) {
          return null;
        }
        return PanelistRoutes.directory(
          admin: false,
          section: 'requests',
          requestId: id,
        );
      },
      routes: _notificationActionRoutes('faculty'),
    ),
    GoRoute(
      path: 'grade-center',
      pageBuilder: _facultySectionPage,
      routes: [
        GoRoute(
          path: 'pending',
          builder: (_, _) => const GradeMasterlistPendingRoute(),
        ),
        GoRoute(
          path: 'grades/:gradeId',
          builder: (_, state) {
            final id = int.parse(state.pathParameters['gradeId']!);
            return AdminGradeTeamDetailRoute(gradeId: id);
          },
        ),
        GoRoute(
          path: 'events/:groupKey',
          builder: (_, state) {
            final key = state.pathParameters['groupKey']!;
            return AdminGradeEventTeamsRoute(groupKey: key);
          },
        ),
      ],
    ),
    GoRoute(path: 'rubrics', pageBuilder: _facultySectionPage),
    GoRoute(path: 'project-archive', pageBuilder: _facultySectionPage),
    GoRoute(path: 'repository-audit', pageBuilder: _facultySectionPage),
    GoRoute(path: 'audit-compliance', pageBuilder: _facultySectionPage),
    GoRoute(
      path: 'deliverables',
      pageBuilder: _facultySectionPage,
      routes: [
        teamCreationRoute(instructor: true),
        _teamRosterRoute(instructor: true),
        GoRoute(
          path: 'teams/:teamId',
          builder: (_, state) => TeamDeliverablesScreen(
            key: ValueKey(state.uri.toString()),
            initialTeamId: int.parse(state.pathParameters['teamId']!),
            initialStage: state.uri.queryParameters['stage'],
            initialScope: state.uri.queryParameters['scope'],
            isAdviser: state.uri.queryParameters['scope'] != 'pit',
            initialTab: state.uri.queryParameters['tab'] == 'defense' ? 3 : 0,
          ),
        ),
      ],
    ),
    GoRoute(path: 'weekly-reports', pageBuilder: _facultySectionPage),
    GoRoute(path: 'adviser-grading', pageBuilder: _facultySectionPage),
    GoRoute(path: 'uploader', pageBuilder: _facultySectionPage),
    GoRoute(path: 'pit-events', pageBuilder: _facultySectionPage),
    GoRoute(path: 'curriculum-analytics', pageBuilder: _facultySectionPage),
  ];
}

GoRoute _teamRosterRoute({bool instructor = false}) => GoRoute(
  path: 'roster',
  builder: (_, state) => TeamRosterScreen(
    key: ValueKey(state.uri.toString()),
    initialYear: state.uri.queryParameters['year'],
    initialSection: state.uri.queryParameters['section'],
    initialEvent: state.uri.queryParameters['event'],
    instructor: instructor,
    initialAction: state.uri.queryParameters['action'],
  ),
);

/// Shared creation/import route for admin, lead and instructor workspaces.
GoRoute teamCreationRoute({bool instructor = false}) => GoRoute(
  path: 'creation',
  builder: (_, state) {
    if (state.uri.queryParameters['tab'] == 'import') {
      final base = state.uri.path.replaceFirst('/creation', '');
      final levelParam = state.uri.queryParameters['level'];
      final normalizedLevel = levelParam
          ?.replaceAll(RegExp(r'\s+(PIT|Capstone)$'), '')
          .trim();
      return Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        body: StudentTeamsScreen(
          key: ValueKey(state.uri.toString()),
          attentionContext: AdminAttentionContext.fromQuery(
            state.uri.queryParameters,
          ),
          mode: instructor
              ? TeamListMode.pitInstructor
              : (base.startsWith('/admin')
                    ? TeamListMode.capstoneAdmin
                    : TeamListMode.pitLead),
          initialBulkImport: true,
          pitYearLevel: normalizedLevel ?? levelParam,
          pitSection: state.uri.queryParameters['section'],
          initialPitEvent: state.uri.queryParameters['event'],
        ),
      );
    }
    return TeamCreationPage(
      key: ValueKey(state.uri.toString()),
      initialTab: 'generate',
      initialLevel: state.uri.queryParameters['level'],
      initialSection: state.uri.queryParameters['section'],
      initialEvent: state.uri.queryParameters['event'],
      importMode: instructor
          ? TeamListMode.pitInstructor
          : state.uri.path.startsWith('/admin/')
          ? TeamListMode.capstoneAdmin
          : TeamListMode.pitLead,
    );
  },
);

Page<void> _adminSectionPage(
  BuildContext context,
  GoRouterState state,
) => NoTransitionPage(
  // Board/import are two URLs for the same workspace, not two mounted boards.
  key: state.uri.path.startsWith(AdminRoutes.defenseBoard)
      ? const ValueKey('admin-defense-board')
      : state.pageKey,
  child: AdminSectionContent(
    section: AdminRoutes.sectionForLocation(state.uri.path)!,
    isImport: state.uri.path == AdminRoutes.defenseScheduleBulkImport,
    userQuery: state.uri.queryParameters,
  ),
);

Page<void> _facultySectionPage(BuildContext context, GoRouterState state) =>
    NoTransitionPage(
      key: FacultyRoutes.sectionForLocation(state.uri.path) == 'defense_board'
          ? const ValueKey('faculty-defense-board')
          : state.pageKey,
      child: FacultySectionContent(
        section: FacultyRoutes.sectionForLocation(state.uri.path)!,
      ),
    );
