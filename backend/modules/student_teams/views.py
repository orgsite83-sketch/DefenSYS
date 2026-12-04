from django.contrib.auth import get_user_model
from django.db import transaction
from django.db.models import Q
from django.shortcuts import get_object_or_404
from rest_framework import status, serializers as drf_serializers
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from defensys_backend.read_projection import ReadAPIView as APIView

from academic_period_management.capstone_mode import (
    capstone_mode_payload,
)
from academic_period_management.models import Semester
from academic_period_management.serializers import SemesterSerializer
from authentication_access_control.audit import audit_scope_metadata, log_high_impact_action
from authentication_access_control.models import SystemAuditLog
from authentication_access_control.scopes import visible_teams_for
from authentication_access_control.workspaces import workspace_teams_for
from user_management.academic_records.models import StudentAcademicRecord
from user_management.academic_records.serializers import StudentOptionSerializer
from user_management.models import SectionInstructorAssignment
from user_management.permissions import IsSystemAdmin, CanManageTeams
from .bulk_import import (
    format_bulk_import_errors,
    import_user_lookup,
    ADVISER_FILTER_ALL,
    build_team_payload_from_row,
    collect_bulk_section_metadata,
    preview_bulk_teams,
    prepare_bulk_row,
    resolve_user_by_full_name,
    validate_bulk_team_row,
    validate_bulk_section_metadata,
)
from .team_levels import levels_for_user, user_is_admin, user_is_pit_lead_only
from urllib.parse import urlencode
from .term_scope import (
    apply_team_scope,
    get_active_semester,
    pit_lead_operating_mode,
    pit_roster_student_ids,
    term_scope_payload,
)
from .models import StudentTeam, TeamAdviserAssignment, TeamMembership, SectionAssignment
from .section_access import sections_for, require_section_write, audit_section
from .serializers import (
    AdviserOptionSerializer,
    BulkTeamRowSerializer,
    StudentTeamSerializer,
    StudentTeamWriteSerializer,
    TeamAdviserAssignmentSerializer,
    SectionAssignmentSerializer,
    SectionDetailsWriteSerializer,
)


User = get_user_model()


def team_audit_values(team, **extra):
    scope = 'pit' if team.is_pit else 'capstone' if team.is_capstone else ''
    values = {
        **audit_scope_metadata(scope=scope, team=team),
        'level': team.level,
        'semester_id': team.semester_id,
    }
    values.update(extra)
    return values


def teams_queryset_for_user(user):
    return visible_teams_for(user)


def user_can_see_full_team_directory(user):
    if not user or not user.is_authenticated:
        return False
    if user_is_admin(user):
        return True
    if getattr(user, 'is_pit_lead', False):
        return True
    if getattr(user, 'is_uploader', False):
        return True
    return False


def active_semester():
    return get_active_semester()


def filter_students_for_pit_roster(students, active, *, pit_lead_year=None, user=None):
    if not active:
        return students.none()
    if user and user_is_pit_lead_only(user) and pit_lead_operating_mode(user, active=active) == 'audit':
        return students.none()

    pit_year = (pit_lead_year or '').strip() or None
    if user and user_is_pit_lead_only(user) and not pit_year:
        pit_year = (getattr(user, 'pit_lead_year', None) or '').strip() or None

    student_ids = pit_roster_student_ids(active, pit_lead_year=pit_year or '', historical=False)
    if not student_ids:
        return students.none()
    return students.filter(pk__in=student_ids)


def options_payload(team_id=None, team_level=None, user=None, include_roster_options=True, event_name=None, workspace=None):
    """
    Get options for team creation/editing.
    
    Args:
        team_id: If provided, includes current team members even if they're in this team
        team_level: If provided, filters students based on team level (PIT/Capstone)
        user: The requesting user (to auto-detect PIT Lead filtering)
        include_roster_options: When False, omits student/adviser pick lists (list API privacy).
        event_name: When provided for PIT, scopes student availability to this specific event.
    """
    active = active_semester()
    role_levels = levels_for_user(user) if user else [choice[0] for choice in StudentTeam.LEVEL_CHOICES]
    capstone_window = capstone_mode_payload(active)
    capstone_window['can_add_capstone2_team'] = bool(user_is_admin(user) and active and active.label == Semester.FIRST)
    pit_events = []
    if active:
        from defense.scheduler.models import PitEventGradingConfig
        from defense.scheduler.event_scope import pit_events_for_user
        pit_configs = pit_events_for_user(user, semester=active, workspace=workspace).order_by('event_name') if user else PitEventGradingConfig.objects.none()
        for cfg in pit_configs:
            ev_year = cfg.year_level
            pit_events.append({
                'id': cfg.pk,
                'team_membership_policy': cfg.team_membership_policy,
                'event_name': cfg.event_name,
                'event_code': cfg.event_code,
                'year_level': ev_year,
                'panel_weight': cfg.panel_weight,
                'peer_weight': cfg.peer_weight,
            })

    if not include_roster_options:
        return {
            'active_semester': SemesterSerializer(active).data if active else None,
            'students': [],
            'advisers': [],
            'levels': role_levels,
            'statuses': [choice[0] for choice in StudentTeam.STATUS_CHOICES],
            'pit_events': pit_events,
            **capstone_window,
        }

    # Get all active students
    students = User.objects.filter(role='student', is_active=True).order_by('username')
    
    # Filter out students based on team level and event
    is_pit_filter = bool(team_level and 'PIT' in team_level.upper()) or user_is_pit_lead_only(user)
    if team_id:
        from .membership_policy import allows_multiple, pit_event_memberships
        current_team = StudentTeam.objects.filter(pk=team_id).first()
        assigned = TeamMembership.objects.filter(team__semester=active).exclude(team_id=team_id)
        if is_pit_filter:
            current_event = current_team.current_defense_stage if current_team else event_name
            assigned = pit_event_memberships(assigned.filter(team__level__icontains='PIT'), current_event)
            if allows_multiple(active, current_event):
                assigned = assigned.none()
        else:
            assigned = assigned.filter(team__level__icontains='Capstone')
        students = students.exclude(pk__in=assigned.values('student_id')).distinct()
    elif is_pit_filter and event_name:
        # For a specific PIT event, only exclude students already in a team for that same event
        from .membership_policy import allows_multiple, pit_event_memberships
        if not allows_multiple(active, event_name):
            assigned = pit_event_memberships(TeamMembership.objects.filter(
                team__semester=active, team__level__icontains='PIT'), event_name)
            students = students.exclude(pk__in=assigned.values('student_id')).distinct()
    elif is_pit_filter:
        # General PIT: exclude students who belong to unassigned PIT teams
        students = students.exclude(
            Q(team_memberships__team__semester=active, team_memberships__team__level__icontains='PIT'),
            Q(team_memberships__team__current_defense_stage__isnull=True) | Q(team_memberships__team__current_defense_stage=''),
        ).distinct()
    else:
        # Historical membership is evidence, not an active placement conflict.
        assigned = TeamMembership.objects.filter(team__semester=active, team__level__icontains='Capstone')
        students = students.exclude(pk__in=assigned.values('student_id'))
    
    # Auto-detect PIT Lead and apply filtering
    is_pit_lead = user and getattr(user, 'is_pit_lead', False)
    is_admin = user_is_admin(user)
    
    # If user is PIT Lead (and not admin), automatically filter for PIT students
    if is_pit_lead and not is_admin:
        team_level = 'PIT'  # Force PIT filtering for PIT Leads
    
    # Filter students based on team level (PIT restrictions via academic records)
    if team_level and 'PIT' in team_level.upper():
        pit_year = None
        if is_pit_lead and not is_admin:
            pit_year = (getattr(user, 'pit_lead_year', None) or '').strip() or None
        students = filter_students_for_pit_roster(
            students,
            active,
            pit_lead_year=pit_year,
            user=user,
        )
    
    advisers = User.objects.filter(
        role__in=['faculty', 'admin'],
        is_active=True,
    ).order_by('-is_adviser', 'first_name', 'last_name', 'username')
    
    payload = {
        'active_semester': SemesterSerializer(active).data if active else None,
        'students': StudentOptionSerializer(students, many=True).data,
        'advisers': AdviserOptionSerializer(advisers, many=True).data,
        'levels': role_levels,
        'statuses': [choice[0] for choice in StudentTeam.STATUS_CHOICES],
        'pit_events': pit_events,
        **capstone_window,
    }
    if user:
        # term_scope_payload must not redefine active_semester (SemesterSerializer dict above).
        payload.update(term_scope_payload(user))
    if capstone_window['can_add_capstone2_team']:
        from .models import StudentCapstoneParticipation
        recorded = set(StudentCapstoneParticipation.objects.filter(state='active', student_id__in=[p['id'] for p in payload['students']],
            placements__isnull=False).values_list('student_id', flat=True))
        for person in payload['students']:
            # A form hint only: authoritative source evidence is checked on save.
            person['requires_capstone2_reference'] = person['id'] not in recorded
    return payload


def counts_payload(queryset=None, stats_base=None, user=None):
    if stats_base is None:
        if user:
            visible = teams_queryset_for_user(user)
            stats_base = apply_team_scope(visible, scope='active', user=user)
        else:
            stats_base = StudentTeam.objects.none()
    current = queryset if queryset is not None else stats_base
    return {
        'all': stats_base.count(),
        'filtered': current.count(),
        'pending': current.filter(status=StudentTeam.STATUS_PENDING).count(),
        'approved': current.filter(status=StudentTeam.STATUS_APPROVED).count(),
        'failed': current.filter(status=StudentTeam.STATUS_FAILED).count(),
        'no_adviser': current.filter(
            adviser__isnull=True,
            level__icontains='Capstone',
        ).count(),
    }


class StudentTeamListCreateView(APIView):
    def get_permissions(self):
        if self.request.method == 'GET':
            return [IsAuthenticated()]
        return [CanManageTeams()]

    def _serialize_teams(self, queryset, user, visible=None):
        if self.request.query_params.get('scope') == 'history':
            from .models import TeamTermParticipation
            from .capstone_lifecycle import historical_payload
            rows = TeamTermParticipation.objects.filter(team__in=visible, closed_at__isnull=False).select_related('semester__school_year')
            active = active_semester()
            covered = list(rows.values_list('team_id', flat=True))
            params = self.request.query_params
            if params.get('semester_id'):
                rows = rows.filter(semester_id=drf_serializers.IntegerField(min_value=1).run_validation(params['semester_id']))
            historical = []
            for row in rows:
                data = historical_payload(row)
                if params.get('event_name') or params.get('level') == 'PIT':
                    continue
                if params.get('level') not in (None, '', 'Capstone', data['level']):
                    continue
                if any(params.get(key) and params[key] != str(data.get(key, '')) for key in ('year_level', 'section')):
                    continue
                if params.get('status') and params['status'] != data.get('status'):
                    continue
                if params.get('search') and params['search'].casefold() not in ' '.join(str(data.get(key, '')) for key in ('name', 'project_title', 'leader_name', 'adviser_name')).casefold():
                    continue
                historical.append(data)
            legacy = queryset.exclude(pk__in=covered)
            return list(StudentTeamSerializer(legacy, many=True, context={'user': user, 'request': self.request}).data) + historical
        from .capstone_lifecycle import lifecycle_prefetches
        from . import participation
        teams = list(queryset.select_related('intake_semester__school_year').prefetch_related(
            'stage_progress__defense_stage', 'roster_details', *lifecycle_prefetches()))
        return StudentTeamSerializer(
            teams,
            many=True,
            context={'user': user, 'request': self.request, '_member_participations':
                     participation.member_participations(team.pk for team in teams if team.is_capstone)},
        ).data

    def get(self, request):
        visible = workspace_teams_for(request.user, request.query_params.get('workspace'))
        scope = request.query_params.get('scope', 'active').strip()
        if scope == 'history' and (request.query_params.get('level') == 'Capstone'
                or request.query_params.get('intake_id')):
            from .capstone_history import history_payload, history_teams_for
            history = history_payload(history_teams_for(request.user,
                request.query_params.get('workspace')), request.query_params, user=request.user)
            teams = history['teams']
            counts = {**counts_payload(visible.none()),
                'all': len({t['id'] for t in teams}), 'filtered': len(teams),
                'total_capstone': len({t['id'] for t in teams})}
            for key, value in (('pending', 'Pending'), ('approved', 'Approved'),
                    ('failed', 'Failed'), ('completed', 'Completed')):
                counts[key] = len({t['id'] for t in teams if t.get('status') == value})
            return Response({**options_payload(user=request.user, include_roster_options=False,
                workspace=request.query_params.get('workspace')), **history,
                'counts': counts, 'roster_context': []})
        queryset = apply_team_scope(visible, scope=scope, user=request.user)
        search = request.query_params.get('search', '').strip()
        level = request.query_params.get('level', '').strip()
        status_filter = request.query_params.get('status', '').strip()

        if search:
            queryset = queryset.filter(
                Q(name__icontains=search)
                | Q(project_title__icontains=search)
                | Q(leader__first_name__icontains=search)
                | Q(leader__last_name__icontains=search)
                | Q(leader__username__icontains=search)
                | Q(adviser__first_name__icontains=search)
                | Q(adviser__last_name__icontains=search)
                | Q(adviser__username__icontains=search)
            )
        if level == 'Capstone':
            queryset = queryset.filter(level__icontains='Capstone')
        elif level == 'PIT':
            queryset = queryset.filter(level__icontains='PIT')
        elif level:
            queryset = queryset.filter(level=level)
        if status_filter:
            queryset = queryset.filter(status=status_filter)

        year_level = request.query_params.get('year_level', '').strip()
        if year_level:
            queryset = queryset.filter(year_level=year_level)

        section = request.query_params.get('section', '').strip()
        if section:
            queryset = queryset.filter(section=section)

        event_name = request.query_params.get('event_name', '').strip()
        if event_name:
            from defense.scheduler.event_scope import pit_events_for_user
            event_config = pit_events_for_user(request.user, semester=active_semester(),
                workspace=request.query_params.get('workspace')).filter(event_name__iexact=event_name).first()
            event_year = event_config.year_level if event_config else None
            if event_config is None:
                queryset = queryset.none()

            from .pit_rosters import filter_teams
            queryset = filter_teams(queryset, event_name)
        elif request.query_params.get('roster_view') == 'current':
            from .pit_rosters import filter_teams
            queryset = filter_teams(queryset, current=True)

        from .pit_rosters import resolve
        roster_context = []
        seen_sections = set()
        pit_cohorts = set(apply_team_scope(visible, scope=request.query_params.get('scope', 'active'), user=request.user)
                          .filter(level__icontains='PIT').order_by().values_list('semester_id', 'year_level'))
        for term_id, year in pit_cohorts:
            from defense.scheduler.models import PitEventGradingConfig
            selected = PitEventGradingConfig.objects.filter(semester_id=term_id, year_level=year,
                event_name__iexact=event_name).first() if event_name else None
            visible_sections = set(visible.filter(semester_id=term_id, year_level=year).values_list('section', flat=True))
            for row in resolve(term_id, year, selected.pk if selected else None).values():
                sec = row.get('section')
                if sec in visible_sections and (year, sec) not in seen_sections:
                    seen_sections.add((year, sec))
                    roster_context.append({**row, 'year_level': year})

        # Get team_level from query params for filtering students
        team_level_filter = request.query_params.get('team_level', '').strip()
        full_dir = user_can_see_full_team_directory(request.user) and request.query_params.get('workspace', '') in ('', 'operations', 'pit_lead')

        stats_base = apply_team_scope(visible, scope='active', user=request.user)
        if level == 'Capstone':
            stats_base = stats_base.filter(level__icontains='Capstone')
        elif level == 'PIT':
            stats_base = stats_base.filter(level__icontains='PIT')
        if event_name or request.query_params.get('roster_view') == 'current':
            from .pit_rosters import filter_teams
            stats_base = filter_teams(stats_base, event_name or None, current=not bool(event_name))

        serialized = self._serialize_teams(queryset, request.user, visible=visible)
        counts = counts_payload(queryset, stats_base=stats_base)
        counts['filtered'] = len(serialized)
        if scope == 'history':
            for key, value in (('pending', 'Pending'), ('approved', 'Approved'), ('failed', 'Failed'), ('completed', 'Completed')):
                counts[key] = sum(row.get('status') == value for row in serialized)
        return Response({
            'teams': serialized,
            'counts': counts,
            'roster_context': roster_context,
            **options_payload(
                team_level=team_level_filter if team_level_filter else None,
                user=request.user,
                include_roster_options=full_dir,
                event_name=event_name or None,
                workspace=request.query_params.get('workspace'),
            ),
            **({'statuses': [choice[0] for choice in StudentTeam.STATUS_CHOICES] + ['Completed', 'Needs review']} if scope == 'history' else {}),
        })

    @transaction.atomic
    def post(self, request):
        # Serialize idempotency and roster confirmation with existing term locks.
        list(Semester.objects.select_for_update().order_by('pk'))
        from .manual_capstone import replay
        existing = replay(request.user, request.data)
        if existing:
            return Response({'team': StudentTeamSerializer(existing, context={'user': request.user}).data,
                             'counts': counts_payload(user=request.user)}, status=status.HTTP_201_CREATED)
        serializer = StudentTeamWriteSerializer(
            data=request.data,
            context={'assigned_by': request.user, 'user': request.user, 'manual_team_entry': True},
        )
        serializer.is_valid(raise_exception=True)
        if 'PIT' in serializer.validated_data['level'] and not serializer.validated_data.get('current_defense_stage'):
            from .pit_rosters import ensure_current
            ensure_current(serializer.validated_data['semester'].pk, serializer.validated_data['year_level'],
                {serializer.validated_data.get('section', '')})
        team = serializer.save()
        if team.is_pit and not team.current_defense_stage:
            from .pit_rosters import register
            register([team], request.user)
        team = teams_queryset_for_user(request.user).get(pk=team.pk)

        return Response({
            'team': StudentTeamSerializer(team, context={'user': request.user}).data,
            'counts': counts_payload(user=request.user),
        }, status=status.HTTP_201_CREATED)


class StudentTeamDetailView(APIView):
    permission_classes = [CanManageTeams]

    def get_object(self, team_id):
        return get_object_or_404(workspace_teams_for(self.request.user,
            self.request.query_params.get('workspace')), pk=team_id)

    def get(self, request, team_id):
        """Get team details with available students for editing"""
        team = self.get_object(team_id)
        if request.query_params.get('semester_id'):
            from .models import TeamTermParticipation
            from .capstone_lifecycle import historical_payload
            row = get_object_or_404(TeamTermParticipation.objects.select_related('semester__school_year'),
                team=team, semester_id=drf_serializers.IntegerField(min_value=1).run_validation(request.query_params['semester_id']), closed_at__isnull=False)
            return Response({'team': historical_payload(row), 'students': [], 'advisers': [], 'read_only': True})
        from .detail_progress import legacy_counts, pit_progress
        selected, events = pit_progress(team, request) if team.is_pit else (None, [])
        return Response({
            'team': StudentTeamSerializer(team, context={'user': request.user,
                'request': request, 'selected_pit_event': selected}).data,
            'team_events': events,
            'selected_event_name': selected.event_name if selected else None,
            **legacy_counts(team, request.user),
            **options_payload(team_id=team_id, team_level=team.level, user=request.user,
                              event_name=selected.event_name if selected else None,
                              workspace=request.query_params.get('workspace'),
                              include_roster_options=request.query_params.get('workspace', '') in ('', 'operations', 'pit_lead')),
        })

    @transaction.atomic
    def patch(self, request, team_id):
        team = self.get_object(team_id)
        from .term_scope import assert_team_writable
        assert_team_writable(request.user, team)
        list(Semester.objects.select_for_update().order_by('pk'))
        from .manual_capstone import replay
        existing = replay(request.user, request.data)
        if existing:
            if existing.pk != team.pk:
                raise drf_serializers.ValidationError('This confirmation belongs to another team.')
            return Response({'team': StudentTeamSerializer(existing, context={'user': request.user}).data})
        
        # Prevent overriding a grade-derived team status
        if 'status' in request.data and request.data['status'] != team.status:
            from grading.grades.models import TeamGrade
            published_grade = TeamGrade.objects.filter(
                team=team, status=TeamGrade.STATUS_PUBLISHED
            ).exists()
            if published_grade:
                return Response(
                    {'status': 'Team status is locked because a published grade exists. Unpublish the grade to change team status.'},
                    status=status.HTTP_409_CONFLICT,
                )

        old_adviser_id = team.adviser_id
        serializer = StudentTeamWriteSerializer(
            team,
            data=request.data,
            context={'team_id': team.id, 'assigned_by': request.user, 'user': request.user, 'manual_team_entry': True},
        )
        serializer.is_valid(raise_exception=True)
        team = serializer.save()
        if old_adviser_id != team.adviser_id:
            log_high_impact_action(
                category=SystemAuditLog.CATEGORY_STUDENT_TEAMS,
                action='team.adviser_change',
                target=team,
                old_values=team_audit_values(team, adviser_id=old_adviser_id),
                new_values=team_audit_values(team, adviser_id=team.adviser_id),
                reason=request.data.get('adviser_change_reason', ''),
                request=request,
            )
        team = teams_queryset_for_user(request.user).get(pk=team.pk)

        return Response({
            'team': StudentTeamSerializer(team, context={'user': request.user}).data,
            'counts': counts_payload(user=request.user),
        })

    @transaction.atomic
    def delete(self, request, team_id):
        team = self.get_object(team_id)
        from .term_scope import assert_team_writable
        from .deletion import deletion_blockers, remove_unused_placements
        from django.db.models.deletion import ProtectedError

        # Match roster import/term activation lock order, then prevent academic
        # evidence from being attached between the checks and the deletion.
        list(Semester.objects.select_for_update().order_by('pk'))
        student_ids = set(team.memberships.values_list('student_id', flat=True)) | {team.leader_id}
        student_ids.update(team.student_placements.values_list('participation__student_id', flat=True))
        list(User.objects.select_for_update().filter(pk__in=student_ids).order_by('pk'))
        team = StudentTeam.objects.select_for_update().get(pk=team.pk)
        assert_team_writable(request.user, team)

        blockers = deletion_blockers(team)
        if blockers:
            return Response({'detail': '\n'.join(blockers)}, status=status.HTTP_409_CONFLICT)

        member_ids = list(team.memberships.values_list('student_id', flat=True))
        audit_values = team_audit_values(
            team,
            name=team.name,
            adviser_id=team.adviser_id,
            member_ids=member_ids,
            status=team.status,
        )
        team_pk = team.pk
        try:
            # A remaining protected reference must roll back placement cleanup.
            with transaction.atomic():
                remove_unused_placements(team)
                team.delete()
        except ProtectedError:
            return Response(
                {'detail': 'This team is referenced by academic history that must be preserved.'},
                status=status.HTTP_409_CONFLICT,
            )
        log_high_impact_action(
            category=SystemAuditLog.CATEGORY_STUDENT_TEAMS,
            action='team.delete',
            target=team,
            target_type='StudentTeam',
            target_id=team_pk,
            old_values=audit_values,
            new_values={'deleted': True},
            request=request,
            strict=True,
        )
        return Response({'counts': counts_payload(user=request.user)}, status=status.HTTP_200_OK)



class TeamAdviserHistoryView(APIView):
    permission_classes = [CanManageTeams]

    def get(self, request, team_id):
        team = get_object_or_404(visible_teams_for(request.user), pk=team_id)
        assignments = (
            TeamAdviserAssignment.objects.filter(team=team)
            .select_related('adviser', 'assigned_by', 'team', 'team__semester')
            .order_by('-assigned_at', '-id')
        )
        return Response({
            'assignments': TeamAdviserAssignmentSerializer(assignments, many=True).data,
        })


def _normalize_adviser_filter(raw):
    value = (raw or ADVISER_FILTER_ALL).strip().lower()
    if value in ('with_adviser', 'without_adviser', 'all'):
        return value
    return ADVISER_FILTER_ALL




def _bulk_rows_for_event(request, rows):
    """Event context is selected in the UI, separate from CSV columns."""
    event_name = request.data.get('event_name', '')
    if not event_name:
        return rows
    from defense.scheduler.event_scope import pit_events_for_user, require_event_management
    from rest_framework.exceptions import ValidationError
    event = pit_events_for_user(request.user, semester=active_semester()).filter(event_name=event_name).first()
    if not event:
        raise ValidationError({'event_name': 'Choose an accessible PIT event in the active term.'})
    require_event_management(request.user, event)
    if event.is_officially_complete:
        raise ValidationError('Completed PIT events are read-only.')
    return [{**row, 'current_defense_stage': event.event_name} if isinstance(row, dict) else row for row in rows]


class BulkImportTeamsPreviewView(APIView):
    permission_classes = [CanManageTeams]

    @import_user_lookup()
    def post(self, request):
        section = request.data.get('section', '').strip()

        rows = request.data.get('teams', [])
        if not isinstance(rows, list):
            return Response({'detail': 'teams must be a list.'}, status=status.HTTP_400_BAD_REQUEST)

        rows = _bulk_rows_for_event(request, rows)
        from academic_period_management.section_naming import normalize_import_sections
        rows, section = normalize_import_sections(rows, active_semester(), section=section,
            year=request.data.get('year_level') or request.data.get('level', '').rsplit(' ', 1)[0]
                or (getattr(request.user, 'pit_lead_year', '') if user_is_pit_lead_only(request.user) else ''))

        adviser_filter = _normalize_adviser_filter(request.data.get('adviser_filter'))
        csv_columns = request.data.get('csv_columns')
        if csv_columns is not None and not isinstance(csv_columns, list):
            csv_columns = None
        is_multi_section = ',' in section
        effective_section = '' if is_multi_section else section
        system_name = request.data.get('system_name', '').strip()
        pm_name = request.data.get('project_manager', '').strip()
        section_meta = collect_bulk_section_metadata(rows, import_section=effective_section,
            system_name=system_name, project_manager=pm_name)
        preview_rows, summary = preview_bulk_teams(
            rows,
            adviser_filter=adviser_filter,
            user=request.user,
            csv_columns=csv_columns,
            section_import=bool(effective_section),
            import_section=effective_section,
            section_metadata=section_meta,
        )

        section_assignment = None

        if effective_section:
            pm_user = None
            pm_error = None
            if pm_name:
                pm_user, pm_error = resolve_user_by_full_name(pm_name, role='student', field_label='Project Manager')
            metadata_errors = [issue for row in preview_rows if row.get('section_metadata_invalid') for issue in row['issues']]
            if metadata_errors:
                pm_error = '; '.join(dict.fromkeys(metadata_errors))
            section_assignment = {
                'section': effective_section,
                'system_name': system_name,
                'project_manager_name': pm_name,
                'project_manager_valid': not pm_error,
                'project_manager_error': pm_error,
            }

        from .import_review import section_import_summaries
        return Response({
            'rows': preview_rows,
            'summary': summary,
            'adviser_filter': adviser_filter,
            'section_assignment': section_assignment,
            'section_summaries': section_import_summaries(rows, preview_rows, active_semester(),
                import_section=effective_section, metadata=section_meta, user=request.user),
        })


class BulkImportTeamsView(APIView):
    permission_classes = [CanManageTeams]

    @transaction.atomic
    @import_user_lookup()
    def post(self, request):
        section = request.data.get('section', '').strip()

        rows = request.data.get('teams', [])
        if not isinstance(rows, list):
            return Response({'detail': 'teams must be a list.'}, status=status.HTTP_400_BAD_REQUEST)

        rows = _bulk_rows_for_event(request, rows)
        from academic_period_management.section_naming import normalize_import_sections
        rows, section = normalize_import_sections(rows, active_semester(), section=section,
            year=request.data.get('year_level') or request.data.get('level', '').rsplit(' ', 1)[0]
                or (getattr(request.user, 'pit_lead_year', '') if user_is_pit_lead_only(request.user) else ''))

        system_name = request.data.get('system_name', '').strip()
        pm_name = request.data.get('project_manager', '').strip()

        is_multi_section = ',' in section
        effective_section = '' if is_multi_section else section

        section_meta = collect_bulk_section_metadata(rows, import_section=effective_section,
            system_name=system_name, project_manager=pm_name)

        adviser_filter = _normalize_adviser_filter(request.data.get('adviser_filter'))
        csv_columns = request.data.get('csv_columns')
        if csv_columns is not None and not isinstance(csv_columns, list):
            csv_columns = None
        created = []
        skipped = []
        errors = []
        imported_rows = []

        preflight, _ = preview_bulk_teams(rows, adviser_filter=adviser_filter,
            user=request.user, csv_columns=csv_columns, section_import=bool(effective_section),
            import_section=effective_section, section_metadata=section_meta)
        batch_conflicts = {r['row']: r['issues'] for r in preflight
            if r.get('batch_conflict') or r.get('section_metadata_invalid')}
        manager_rows = {index for meta in section_meta.values() for index in meta.get('manager_member_rows', ())}
        ordered_rows = sorted(enumerate(rows, start=1), key=lambda item: item[0] not in manager_rows)

        for index, row in ordered_rows:
            team_name = (row.get('team_name') or '').strip()
            if index in batch_conflicts:
                errors.append({'row': index, 'sheet_row': index + 1,
                    'team_name': team_name, 'errors': batch_conflicts[index]})
                continue
            prepared, prep_issues = prepare_bulk_row(
                row,
                request.user,
                check_template=True,
                csv_columns=csv_columns,
                section_import=bool(effective_section),
                import_section=effective_section,
            )
            if prep_issues:
                errors.append({
                    'row': index,
                    'sheet_row': index + 1,
                    'team_name': team_name,
                    'errors': prep_issues,
                })
                continue

            row_serializer = BulkTeamRowSerializer(
                data=prepared,
                context={
                    'user': request.user,
                    'section_import': bool(effective_section),
                    'import_section': effective_section,
                },
            )
            if not row_serializer.is_valid():
                errors.append({
                    'row': index,
                    'sheet_row': index + 1,
                    'team_name': team_name,
                    'errors': format_bulk_import_errors(row_serializer.errors),
                })
                continue

            result = validate_bulk_team_row(
                row_serializer.validated_data,
                adviser_filter=adviser_filter,
                user=request.user,
                csv_columns=csv_columns,
                section_import=bool(effective_section),
                import_section=effective_section,
            )
            team_name = result['team_name']
            if not result['ready']:
                if result['issues']:
                    errors.append({
                        'row': index,
                        'sheet_row': index + 1,
                        'team_name': team_name,
                        'errors': result['issues'],
                    })
                else:
                    skipped.append({
                        'row': index,
                        'sheet_row': index + 1,
                        'team_name': team_name,
                        'reason': 'filtered_by_adviser',
                    })
                continue

            payload = build_team_payload_from_row(result, user=request.user)
            from .participation import existing_roster
            prior_roster = existing_roster(payload['member_ids'], active_semester(), payload['name'], payload['level']) if 'Capstone' in payload['level'] else None
            serializer = StudentTeamWriteSerializer(
                instance=prior_roster,
                data=payload,
                context={
                    'assigned_by': request.user,
                    'user': request.user,
                    'section_import': bool(effective_section),
                    'import_section': effective_section,
                },
            )
            if not serializer.is_valid():
                errors.append({
                    'row': index,
                    'sheet_row': index + 1,
                    'team_name': team_name,
                    'errors': format_bulk_import_errors(serializer.errors),
                })
                continue

            # Commit the section instructor with the team so failed rows cannot
            # create assignments, and PIT imports never promote a project adviser.
            from rest_framework.exceptions import PermissionDenied, ValidationError
            try:
                with transaction.atomic():
                    selected_semester = Semester.objects.select_for_update().get(pk=serializer.validated_data['semester'].pk)
                    if not selected_semester.is_active:
                        raise PermissionDenied('The target academic period is no longer active.')
                    list(SectionAssignment.objects.select_for_update().filter(semester=selected_semester, section=serializer.validated_data.get('section', '')))
                    result = validate_bulk_team_row(row_serializer.validated_data, adviser_filter=adviser_filter,
                        user=request.user, csv_columns=csv_columns, section_import=bool(effective_section), import_section=effective_section)
                    if not result['ready']:
                        raise ValidationError(result['issues'] or 'The import context changed. Refresh the preview.')
                    meta = section_meta.get(serializer.validated_data.get('section', ''))
                    if meta:
                        validate_bulk_section_metadata(meta, request.user, selected_semester,
                            serializer.validated_data['year_level'], serializer.validated_data['section'],
                            member_ids=result['member_ref_map'].values())
                    from .pit_rosters import ensure_current, register
                    if 'PIT' in serializer.validated_data['level'] and not serializer.validated_data.get('current_defense_stage'):
                        ensure_current(selected_semester.pk, serializer.validated_data['year_level'],
                            {serializer.validated_data.get('section', '')})
                    team = serializer.save(
                        concept_assignment=result['concept_assignment'],
                        setup_pending=not bool(row_serializer.validated_data.get('team_name')),
                        project_pending=not bool(row_serializer.validated_data.get('project_title')))
                    if team.is_pit and not team.current_defense_stage:
                        register([team], request.user)
                    elif team.is_pit and team.current_defense_stage:
                        from defense.scheduler.models import PitEventGradingConfig
                        event = PitEventGradingConfig.objects.filter(
                            semester=selected_semester,
                            year_level=team.year_level,
                            event_name__iexact=team.current_defense_stage,
                        ).first()
                        if event:
                            register([team], request.user, event=event, replace=False)
                            from .models import PITRosterTeamDetails
                            from django.utils import timezone
                            defaults = {'name': team.name, 'project_title': team.project_title,
                                'confirmed_at': None if team.setup_pending else timezone.now()}
                            PITRosterTeamDetails.objects.create(team=team, **defaults)
                            PITRosterTeamDetails.objects.create(team=team, event=event, **{
                                **defaults, 'confirmed_at': None,
                                'opened_at': timezone.now() if team.setup_pending or team.project_pending else None})
                    meta = section_meta.get(team.section)
                    if meta:
                        pm_user = validate_bulk_section_metadata(meta, request.user,
                            team.semester, team.year_level, team.section)
                        existing = SectionAssignment.objects.select_for_update().filter(semester=team.semester, section=team.section).first()
                        old = SectionAssignmentSerializer(existing).data if existing else {}
                        assignment, new_section = SectionAssignment.objects.update_or_create(semester=team.semester, section=team.section,
                            defaults={'year_level': team.year_level,
                                'system_name': meta['system_name'] or (existing.system_name if existing else ''),
                                'project_manager': pm_user or (existing.project_manager if existing else None)})
                        audit_section(request, assignment, 'section_assignment.create' if new_section else 'section_assignment.update', old)
                    if result['instructor'] is not None:
                        from user_management.instructor_assignments import assign_section_instructor
                        assign_section_instructor(request.user, result['instructor'], team.semester,
                            team.year_level, team.section, request=request)
            except (PermissionDenied, ValidationError) as exc:
                errors.append({'row': index, 'sheet_row': index + 1, 'team_name': team_name,
                    'errors': format_bulk_import_errors(exc.detail)})
                continue
            created.append(team)
            imported_rows.append(index)

        # Dependency ordering is internal; API rows retain the uploaded order.
        imported = sorted(zip(imported_rows, created), key=lambda item: item[0])
        imported_rows = [index for index, _ in imported]
        created = [team for _, team in imported]
        errors.sort(key=lambda item: item['row'])
        skipped.sort(key=lambda item: item['row'])
        if errors and (any(team.is_capstone for team in created) or any('Capstone' in row.get('level', '') for row in preflight)):
            transaction.set_rollback(True)
            return Response({'created': [], 'created_count': 0, 'imported_rows': [], 'errors': errors,
                'error_count': len(errors), 'detail': 'No Capstone roster changes were saved. Correct the listed rows and review again.'}, status=400)
        return Response({
            'created': StudentTeamSerializer(created, many=True).data,
            'created_count': len(created),
            'imported_rows': imported_rows,
            'skipped': skipped,
            'skipped_count': len(skipped),
            'errors': errors,
            'error_count': len(errors),
            'counts': counts_payload(user=request.user),
            'adviser_filter': adviser_filter,
        }, status=status.HTTP_201_CREATED if created else status.HTTP_200_OK)


class SectionDetailsView(APIView):
    permission_classes = [CanManageTeams]

    def get(self, request, team_id):
        from .sections import section_context, section_payload

        return Response(section_payload(*section_context(request.user, team_id), actor=request.user))

    def patch(self, request, team_id):
        from .sections import update_section

        serializer = SectionDetailsWriteSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        return Response(update_section(request, team_id, serializer.validated_data))


class SectionAssignmentListCreateView(APIView):
    def get_permissions(self):
        if self.request.method == 'GET':
            return [IsAuthenticated()]
        return [CanManageTeams()]

    def get(self, request):
        active = active_semester()
        if not active:
            return Response([])
        queryset = sections_for(request.user).filter(semester=active)
        serializer = SectionAssignmentSerializer(queryset, many=True)
        return Response(serializer.data)

    @transaction.atomic
    def post(self, request):
        active = active_semester()
        if not active:
            return Response({'detail': 'No active semester is configured.'}, status=status.HTTP_400_BAD_REQUEST)

        section = request.data.get('section', '').strip()
        year_level = request.data.get('year_level', '').strip()
        system_name = request.data.get('system_name', '').strip()
        pm_id = request.data.get('project_manager_id')

        if not section:
            return Response({'section': 'Section is required.'}, status=status.HTTP_400_BAD_REQUEST)
        if not year_level:
            return Response({'year_level': 'Year level is required.'}, status=status.HTTP_400_BAD_REQUEST)

        pm = None
        if pm_id:
            pm = get_object_or_404(User, pk=pm_id, role='student')

        existing = SectionAssignment.objects.select_for_update().filter(semester=active, section=section).first()
        if existing:
            require_section_write(request.user, active, existing.year_level, existing.section)
        require_section_write(request.user, active, year_level, section, pm)
        old = SectionAssignmentSerializer(existing).data if existing else {}
        assignment, created = SectionAssignment.objects.update_or_create(
            section=section,
            semester=active,
            defaults={
                'year_level': year_level,
                'system_name': system_name,
                'project_manager': pm,
            }
        )
        audit_section(request, assignment, 'section_assignment.create' if created else 'section_assignment.update', old)
        return Response(SectionAssignmentSerializer(assignment).data, status=status.HTTP_201_CREATED)


class SectionAssignmentDetailView(APIView):
    permission_classes = [CanManageTeams]

    def get_object(self, pk):
        return get_object_or_404(sections_for(self.request.user), pk=pk)

    def get(self, request, pk):
        assignment = self.get_object(pk)
        return Response(SectionAssignmentSerializer(assignment).data)

    @transaction.atomic
    def patch(self, request, pk):
        assignment = self.get_object(pk)
        assignment = SectionAssignment.objects.select_for_update().select_related('semester').get(pk=assignment.pk)
        require_section_write(request.user, assignment.semester, assignment.year_level, assignment.section)
        old = SectionAssignmentSerializer(assignment).data
        data = request.data
        if 'year_level' in data:
            assignment.year_level = data['year_level']
        if 'system_name' in data:
            assignment.system_name = data['system_name']
        if 'project_manager_id' in data:
            pm_id = data['project_manager_id']
            if pm_id:
                assignment.project_manager = get_object_or_404(User, pk=pm_id, role='student')
            else:
                assignment.project_manager = None
        require_section_write(request.user, assignment.semester, assignment.year_level, assignment.section, assignment.project_manager)
        assignment.save()
        audit_section(request, assignment, 'section_assignment.update', old)
        return Response(SectionAssignmentSerializer(assignment).data)

    @transaction.atomic
    def delete(self, request, pk):
        assignment = self.get_object(pk)
        assignment = SectionAssignment.objects.select_for_update().select_related('semester').get(pk=assignment.pk)
        require_section_write(request.user, assignment.semester, assignment.year_level, assignment.section)
        audit_section(request, assignment, 'section_assignment.delete', SectionAssignmentSerializer(assignment).data)
        assignment.delete()
        return Response(status=status.HTTP_204_NO_CONTENT)


class StudentTeamSendReminderView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request, team_id):
        user = request.user
        team = get_object_or_404(StudentTeam, pk=team_id)

        # Permissions check: Admins can remind any team. PIT leads can remind PIT teams in their year.
        is_admin = user_is_admin(user)
        is_pit_lead = getattr(user, 'is_pit_lead', False)

        if not is_admin:
            if not is_pit_lead:
                return Response({'detail': 'Only administrators and PIT leads can send reminders.'}, status=status.HTTP_403_FORBIDDEN)
            # PIT Lead verification:
            pit_lead_year = (getattr(user, 'pit_lead_year', None) or '').strip()
            if not team.is_pit:
                return Response({'detail': 'PIT leads can only send reminders to PIT teams.'}, status=status.HTTP_403_FORBIDDEN)
            if pit_lead_year and team.year_level != pit_lead_year:
                return Response({'detail': f'You can only remind {pit_lead_year} teams.'}, status=status.HTTP_403_FORBIDDEN)

        stage_label = request.data.get('stage_label', '').strip()
        if not stage_label:
            return Response({'detail': 'stage_label is required.'}, status=status.HTTP_400_BAD_REQUEST)

        # Import notification and deliverable modules locally
        from notifications.models import Notification
        from repository.deliverables.services import get_deliverable_definitions_for_team, submissions_for
        from repository.deliverables.models import DeliverableSubmission

        definitions = get_deliverable_definitions_for_team(team, stage_label)
        submitted = submissions_for(team, stage_label)

        missing_list = []
        deliverable_id = request.data.get('deliverable_id')
        if deliverable_id is not None:
            from repository.deliverables.reminders import requirement_reminder_state
            if not isinstance(deliverable_id, str) or not deliverable_id.strip():
                return Response({'detail': 'deliverable_id must be a nonempty string.'}, status=status.HTTP_400_BAD_REQUEST)
            deliverable_id = deliverable_id.strip()
            requirement = requirement_reminder_state(team, stage_label, deliverable_id)
            if requirement is None:
                return Response({'detail': 'Deliverable not found for this team and stage.'}, status=status.HTTP_404_NOT_FOUND)
            if requirement['complete']:
                return Response({'detail': 'This deliverable already has its required files.'}, status=status.HTTP_409_CONFLICT)
            missing_list.append(f"- {requirement['label']} (Missing files or corrections required)")
        else:
            for item in definitions:
                if item['type'] == 'pre' and item['required']:
                    sub = submitted.get(item['id'])
                    if not sub:
                        missing_list.append(f"- {item['label']} (Not Submitted)")
                    elif sub.status == DeliverableSubmission.STATUS_REJECTED:
                        feedback_str = f" - Feedback: {sub.feedback}" if sub.feedback else ""
                        missing_list.append(f"- {item['label']} (Rejected{feedback_str})")

        leader = team.leader
        if not leader:
            return Response({'detail': 'This team has no leader assigned.'}, status=status.HTTP_400_BAD_REQUEST)

        notified_user_ids = set()
        notification_target = {'team_id': team.pk, 'stage_label': stage_label, 'action_kind': 'deliverables',
                               'deliverable_task': 'submit' if missing_list else 'endorse'}
        if deliverable_id is not None:
            notification_target.update(deliverable_id=deliverable_id, deliverable_task='requirement_upload')

        message_body = (
            f"Dear {leader.first_name} {leader.last_name},\n\n"
            f"This is a reminder that your team ({team.name}) has pending/incomplete deliverables for '{stage_label}'. "
            "Please review and submit the following requirements as soon as possible:\n\n"
        )
        if missing_list:
            message_body += "\n".join(missing_list)
        else:
            message_body += "- Pending overall stage endorsement or review of pre-defense files."

        message_body += f"\n\nSent by: {user.first_name} {user.last_name}\n\nRegards,\nDefenSYS Scheduler System"

        # Notify leader
        Notification.objects.create(
            recipient=leader,
            sender=user,
            title=f"Action Required: Pending Deliverables for {stage_label}",
            message=message_body,
            workspace='student', priority='HIGH', action_route='/student',
            action_payload=notification_target,
        )
        notified_user_ids.add(leader.id)

        # Notify other members
        for membership in team.memberships.select_related('student').all():
            member = membership.student
            if member and member.id not in notified_user_ids:
                member_body = (
                    f"Dear {member.first_name} {member.last_name},\n\n"
                    f"This is a reminder that your team ({team.name}) has pending/incomplete deliverables for '{stage_label}'. "
                    "Please review and submit the following requirements as soon as possible:\n\n"
                )
                if missing_list:
                    member_body += "\n".join(missing_list)
                else:
                    member_body += "- Pending overall stage endorsement or review of pre-defense files."

                member_body += f"\n\nSent by: {user.first_name} {user.last_name}\n\nRegards,\nDefenSYS Scheduler System"

                Notification.objects.create(
                    recipient=member,
                    sender=user,
                    title=f"Action Required: Pending Deliverables for {stage_label}",
                    message=member_body,
                    workspace='student', priority='HIGH', action_route='/student',
                    action_payload=notification_target,
                )
                notified_user_ids.add(member.id)

        # CC Adviser/Instructor
        adviser = team.adviser
        if adviser and adviser.id not in notified_user_ids:
            adviser_body = (
                f"Dear {adviser.first_name} {adviser.last_name},\n\n"
                f"This is a copy of the reminder sent to team {team.name} (Led by {leader.first_name} {leader.last_name}) "
                f"regarding pending/incomplete deliverables for '{stage_label}':\n\n"
            )
            if missing_list:
                adviser_body += "\n".join(missing_list)
            else:
                adviser_body += "- Pending overall stage endorsement or review of pre-defense files."
            
            adviser_body += f"\n\nSent by: {user.first_name} {user.last_name}\n\nRegards,\nDefenSYS Scheduler System"
            
            Notification.objects.create(
                recipient=adviser,
                sender=user,
                title=f"CC Reminder: Team {team.name} Pending Deliverables ({stage_label})",
                message=adviser_body,
                workspace='adviser',
                action_route='/faculty/deliverables?workspace=adviser',
                action_payload=notification_target,
            )
            notified_user_ids.add(adviser.id)

        # CC Section Instructor(s)
        from user_management.models import SectionInstructorAssignment
        assignments = SectionInstructorAssignment.objects.filter(
            semester=team.semester,
            year_level=team.year_level,
            section=team.section,
            is_active=True
        ).select_related('faculty')
        
        # Each duty keeps its own inbox, including duties held by an admin.
        notified_instructors = set()
        for assignment in assignments:
            instructor = assignment.faculty
            if instructor and instructor.id not in notified_instructors:
                inst_body = (
                    f"Dear {instructor.first_name} {instructor.last_name},\n\n"
                    f"This is a copy of the reminder sent to team {team.name} (Led by {leader.first_name} {leader.last_name}) "
                    f"regarding pending/incomplete deliverables for '{stage_label}':\n\n"
                )
                if missing_list:
                    inst_body += "\n".join(missing_list)
                else:
                    inst_body += "- Pending overall stage endorsement or review of pre-defense files."
                
                inst_body += f"\n\nSent by: {user.first_name} {user.last_name}\n\nRegards,\nDefenSYS Scheduler System"
                
                Notification.objects.create(
                    recipient=instructor,
                    sender=user,
                    title=f"CC Reminder: Team {team.name} Pending Deliverables ({stage_label})",
                    message=inst_body,
                    workspace='pit_instructor',
                    action_route='/faculty/deliverables?' + urlencode({'workspace': 'instructor',
                        'workspaceYear': team.year_level, 'workspaceSection': team.section}),
                    action_payload=notification_target,
                )
                notified_instructors.add(instructor.id)
                notified_user_ids.add(instructor.id)

        return Response({
            'status': 'success',
            'message': f'Reminder successfully sent to team {team.name} members (and CCed adviser/instructors).'
        })

