from django.db import transaction
from django.shortcuts import get_object_or_404
from rest_framework import serializers
from rest_framework.exceptions import PermissionDenied, ValidationError
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response

from defensys_backend.read_projection import ReadAPIView
from authentication_access_control.audit import log_high_impact_action
from authentication_access_control.models import SystemAuditLog
from .models import SectionNamingPattern, Semester
from .services import active_semester
from .section_naming import (DEFAULT_PATTERN, YEARS, effective_pattern, known_sections,
    patterns, render_section, section_key, section_letter, validate_pattern)


def naming_permissions(actor, year, semester):
    from student_teams.team_levels import is_capstone_scope
    admin = actor.is_superuser or actor.role == 'admin'
    lead = (getattr(actor, 'is_pit_lead', False) and actor.pit_lead_year == year
        and semester is not None and not is_capstone_scope(year, semester))
    manager = (admin or lead) and getattr(actor, '_workspace', '') != 'instructor'
    return admin, manager


class SectionNamingView(ReadAPIView):
    permission_classes = [IsAuthenticated]

    def _context(self, request):
        year = request.query_params.get('year_level', '')
        if year not in YEARS:
            raise ValidationError({'year_level': 'Choose a year level from 1st Year to 4th Year.'})
        semester = active_semester()
        requested = request.query_params.get('semester_id')
        if request.method == 'GET' and requested:
            semester_id = serializers.IntegerField(min_value=1).run_validation(requested)
            if not semester or semester_id != semester.pk:
                if not (request.user.is_superuser or request.user.role == 'admin'):
                    raise PermissionDenied('Historical section lists are available to administrators only.')
                semester = get_object_or_404(Semester, pk=semester_id)
        return year, semester

    def get(self, request):
        from user_management.models import SectionInstructorAssignment
        year, semester = self._context(request)
        admin, manager = naming_permissions(request.user, year, semester)
        assignments = SectionInstructorAssignment.objects.filter(semester=semester,
            year_level=year, is_active=True) if semester else SectionInstructorAssignment.objects.none()
        if not manager:
            assignments = assignments.filter(faculty=request.user)
            if not assignments.exists():
                raise PermissionDenied('This section list is outside your assigned scope.')
        settings = patterns()
        pattern = effective_pattern(year, settings)
        existing = known_sections(semester.pk, year) if semester else []
        if not manager:
            existing = list(assignments.values_list('section', flat=True))
        occupied = {section_key(label) for label in existing}
        generated = []
        if manager:
            # Always offer a full alphabet plus the next free suffix beyond Z.
            index = 1
            while index <= 26 or not generated:
                label = render_section(pattern, year, section_letter(index))
                if section_key(label) not in occupied:
                    generated.append(label)
                index += 1
        assigned = set(assignments.values_list('section', flat=True))
        unassigned = [s for s in existing if s not in assigned]
        return Response({
            'year_level': year, 'semester_id': semester.pk if semester else None,
            'pattern': pattern, 'school_pattern': settings.get('', DEFAULT_PATTERN),
            'override_pattern': settings.get(year), 'can_edit': bool(manager and semester and semester.is_active),
            'can_edit_school': bool(admin and manager and semester and semester.is_active),
            'existing_sections': existing, 'generated_sections': generated,
            'assigned_sections': sorted(assigned),
            'default_section': next(iter(unassigned or generated or existing), ''),
            'preview': [render_section(pattern, year, letter) for letter in ('A', 'B', 'C')],
        })

    @transaction.atomic
    def patch(self, request):
        year, semester = self._context(request)
        if semester:
            semester = Semester.objects.select_for_update().get(pk=semester.pk)
            if not semester.is_active:
                raise ValidationError('The active semester changed. Reload section naming before saving.')
        admin, manager = naming_permissions(request.user, year, semester)
        if not manager or not semester:
            raise PermissionDenied('Only administrators and the assigned PIT lead can edit section naming.')
        if request.data.get('semester_id') != semester.pk:
            raise ValidationError('The active semester changed. Reload section naming before saving.')
        target = request.data.get('scope', 'year')
        if target not in ('year', 'school') or (target == 'school' and not admin):
            raise PermissionDenied('Only administrators can change the school default.')
        # One shared lock also serializes creation/reset of year overrides.
        root, _ = SectionNamingPattern.objects.get_or_create(year_level='', defaults={'pattern': DEFAULT_PATTERN})
        root = SectionNamingPattern.objects.select_for_update().get(pk=root.pk)
        settings = patterns()
        old = settings.get('', DEFAULT_PATTERN) if target == 'school' else settings.get(year)
        if 'expected_pattern' not in request.data or request.data['expected_pattern'] != old:
            raise ValidationError('Section naming changed. Reload it before saving.')
        reset = request.data.get('reset') is True
        if reset and target == 'school':
            raise ValidationError('Reset a year override to use the school default.')
        pattern = None if reset else validate_pattern(request.data.get('pattern'))
        if reset:
            SectionNamingPattern.objects.filter(pk=year).delete()
        else:
            SectionNamingPattern.objects.update_or_create(year_level='' if target == 'school' else year,
                defaults={'pattern': pattern, 'updated_by': request.user})
        log_high_impact_action(category=SystemAuditLog.CATEGORY_ACADEMIC_PERIOD,
            action='section_naming.update', target=root, request=request, strict=True,
            old_values={'scope': target, 'year_level': year, 'pattern': old},
            new_values={'scope': target, 'year_level': year, 'pattern': pattern})
        return self.get(request)
