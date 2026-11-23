"""Re-demo records use the ordinary minutes model, editor, PDF and signing stages."""
import uuid

from django.core.exceptions import ValidationError
from django.db import transaction
from django.utils import timezone
from django.http import HttpResponse
from django.shortcuts import get_object_or_404
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from defense.redemo import services as demos
from .models import DefenseMinutes
from .serializers import DefenseMinutesSerializer
from .services import sync_panelist_comments
from .pdf_generator import generate_minutes_pdf


def validate_draft(appointment, data, *, complete=False):
    if not isinstance(data, dict) or set(data) - {'results', 'remarks', 'appointment_token'}:
        raise ValidationError('Record demonstration results in the minutes.')
    if data.get('appointment_token') != demos.token(appointment):
        raise ValidationError('The re-demo appointment changed. Reload the minutes before saving.')
    results, remarks = data.get('results', []), data.get('remarks', '')
    if not isinstance(results, list) or not isinstance(remarks, str) or len(remarks) > 5000:
        raise ValidationError('Use demonstration results and remarks of up to 5000 characters.')
    keys = {row['id'] for row in appointment.requirements}
    seen = set()
    for row in results:
        if (not isinstance(row, dict) or set(row) != {'requirement_id', 'status'}
                or not isinstance(row['requirement_id'], str) or row['requirement_id'] not in keys
                or row['requirement_id'] in seen or row['status'] not in ('satisfied', 'needs_work')):
            raise ValidationError('Record one valid result for each required demonstration.')
        seen.add(row['requirement_id'])
    if complete and (not keys or seen != keys):
        raise ValidationError('Record the panel decision for every required demonstration.')
    return {'results': results, 'remarks': remarks.strip(), 'appointment_token': data['appointment_token']}


def draft_ready(minutes):
    try:
        validate_draft(minutes.re_demo, minutes.decision_draft, complete=True)
        return True
    except ValidationError:
        return False


def review_token(minutes):
    return demos.digest([minutes.pk, minutes.status, str(minutes.updated_at), demos.token(minutes.re_demo),
        minutes.decision_draft, minutes.outcome_snapshot, demos.current_panel_feedback(minutes.re_demo),
        [(row.pk, row.comments, str(row.updated_at)) for row in minutes.current_panelist_comments]])


def require_available(appointment):
    demos._current(appointment.source)
    if (appointment.status != 'scheduled' or appointment.operation_state != 'normal'
            or appointment.source_revision != appointment.source.revision
            or appointment.scheduled_date > timezone.localdate()):
        raise ValidationError('Minutes cannot be signed for this re-demo in its current state.')


class ReDemoMinutesView(APIView):
    permission_classes = [IsAuthenticated]
    action = 'detail'

    def appointment(self, request, appointment_id, *, lock=False):
        if getattr(request.user, 'role', '') == 'student' or getattr(request.user, 'is_guest_panelist', False):
            raise PermissionDenied('Re-demo minutes are available to assigned institutional staff.')
        appointment = get_object_or_404(demos.visible(request.user), pk=appointment_id)
        if lock:
            from student_teams.models import StudentTeam
            from defense.scheduler.models import DefenseSchedule
            from grading.grades.outcome_models import DefenseOutcome
            StudentTeam.objects.select_for_update().get(pk=appointment.source.schedule.team_id)
            DefenseSchedule.objects.select_for_update().get(pk=appointment.source.schedule_id)
            DefenseOutcome.objects.select_for_update().get(pk=appointment.source_id)
            from defense.redemo.models import ReDemoAppointment
            appointment = ReDemoAppointment.objects.select_for_update().get(pk=appointment.pk)
        return appointment

    def minutes(self, appointment, *, create=False):
        minutes = DefenseMinutes.objects.filter(re_demo=appointment).first()
        if not minutes and create and appointment.documenter_id and appointment.status == 'scheduled':
            schedule = appointment.source.schedule
            adviser = schedule.team.adviser
            minutes = DefenseMinutes.objects.create(re_demo=appointment, team_name=schedule.team.name,
                project_title=schedule.project_title_snapshot or schedule.team.project_title or '',
                adviser_name=(adviser.get_full_name() or adviser.username) if adviser else '',
                defense_stage_label=f'Re-demo · {schedule.stage_label}',
                defense_date=appointment.scheduled_date, defense_time=appointment.start_time,
                room=appointment.room, documenter_name=appointment.documenter.get_full_name() or appointment.documenter.username)
        if minutes is None:
            from rest_framework.exceptions import NotFound
            raise NotFound('No minutes exist for this re-demo. Earlier recorded results remain in its history.')
        return minutes

    @transaction.atomic
    def get(self, request, appointment_id):
        appointment = self.appointment(request, appointment_id, lock=self.action == 'detail')
        minutes = self.minutes(appointment, create=self.action == 'detail' and demos.can_record(appointment, request.user))
        if minutes.status == 'draft' and not self.can_view_draft(appointment, request.user):
            raise PermissionDenied('Re-demo minutes are available to the panel after submission.')
        if self.action == 'detail':
            if minutes.status == 'draft':
                # A deliberate reload adopts the current booking while preserving
                # notes. Older editors and PDF tokens still fail stale checks.
                draft = {**minutes.decision_draft, 'appointment_token': demos.token(appointment)}
                metadata = (appointment.scheduled_date, appointment.start_time, appointment.room,
                    appointment.documenter.get_full_name() or appointment.documenter.username)
                if (draft != minutes.decision_draft or metadata != (minutes.defense_date,
                        minutes.defense_time, minutes.room, minutes.documenter_name)):
                    minutes.decision_draft = draft
                    minutes.defense_date, minutes.defense_time, minutes.room, minutes.documenter_name = metadata
                    minutes.save()
            sync_panelist_comments(minutes)
            return Response(DefenseMinutesSerializer(minutes, context={'request': request}).data)
        if self.action == 'pdf' and (minutes.status != 'completed' or not minutes.pdf_file):
            return Response({'detail': 'The signed PDF is not finalized yet.'}, status=400)
        reviewed = review_token(minutes)
        if minutes.status == 'completed' and minutes.pdf_file:
            with minutes.pdf_file.open('rb') as saved:
                content = saved.read()
        else:
            content = generate_minutes_pdf(minutes, draft=True)
        response = HttpResponse(content, content_type='application/pdf')
        response['Cache-Control'] = 'no-store'
        response['Content-Disposition'] = 'inline; filename="re_demo_minutes.pdf"'
        response['X-Minutes-Status'] = minutes.status
        response['X-Minutes-Review-Token'] = reviewed
        return response

    def can_view_draft(self, appointment, actor):
        from authentication_access_control.scopes import is_admin_user
        from authentication_access_control.workspace_roles import is_adviser
        return (demos.can_record(appointment, actor) or is_admin_user(actor)
                or is_adviser(actor, appointment.source.schedule.team))

    @transaction.atomic
    def patch(self, request, appointment_id):
        appointment = self.appointment(request, appointment_id, lock=True)
        if not demos.can_record(appointment, request.user):
            raise PermissionDenied('Only the assigned documenter can edit these minutes.')
        minutes = self.minutes(appointment)
        try:
            require_available(appointment)
            if minutes.status != 'draft':
                raise ValidationError('Signed minutes are locked.')
            data = request.data
            if not isinstance(data, dict) or set(data) - {'comments', 'decision_draft'}:
                raise ValidationError('Save minutes comments and the demonstration decision draft.')
            draft = validate_draft(appointment, data.get('decision_draft', minutes.decision_draft))
            sync_panelist_comments(minutes)
            comments = {row.pk: row for row in minutes.current_panelist_comments}
            updates = data.get('comments', [])
            if not isinstance(updates, list) or any(not isinstance(row, dict)
                    or not isinstance(row.get('id'), int) or row.get('id') not in comments
                    or not isinstance(row.get('comments'), str) for row in updates):
                raise ValidationError('The panel assignment changed. Reload the minutes before saving.')
            for row in updates:
                comment = comments[row['id']]
                comment.comments = row['comments']
                comment.save(update_fields=['comments', 'updated_at'])
            minutes.decision_draft = draft
            minutes.defense_date, minutes.defense_time, minutes.room = appointment.scheduled_date, appointment.start_time, appointment.room
            minutes.documenter_name = appointment.documenter.get_full_name() or appointment.documenter.username
            minutes.save()
        except ValidationError as exc:
            transaction.set_rollback(True)
            return Response({'detail': ' '.join(exc.messages)}, status=400)
        return Response(DefenseMinutesSerializer(minutes, context={'request': request}).data)

    @transaction.atomic
    def post(self, request, appointment_id):
        appointment = self.appointment(request, appointment_id, lock=True)
        minutes = self.minutes(appointment)
        from authentication_access_control.workspace_roles import is_adviser
        from authentication_access_control.scopes import is_admin_user
        permitted = {'submit': demos.can_record(appointment, request.user),
            'sign-adviser': is_adviser(request.user, appointment.source.schedule.team),
            'sign-chairman': is_admin_user(request.user)}
        if not permitted.get(self.action):
            raise PermissionDenied('Only the assigned signer can sign at this step.')
        expected = {'submit': 'draft', 'sign-adviser': 'submitted', 'sign-chairman': 'adviser_signed'}[self.action]
        try:
            require_available(appointment)
            if minutes.status != expected:
                raise ValidationError('These minutes are not ready for this signature.')
            if not request.user.e_signature:
                raise ValidationError('Please upload your e-signature first.')
            if self.action == 'submit':
                sync_panelist_comments(minutes)
            if not request.data.get('review_token') or request.data['review_token'] != review_token(minutes):
                raise ValidationError('The minutes or appointment changed. Review the current PDF before signing.')
            draft = validate_draft(appointment, minutes.decision_draft, complete=True)
            now = timezone.now()
            if self.action == 'submit':
                comments = minutes.current_panelist_comments
                if not comments or any(not row.comments.strip() for row in comments):
                    raise ValidationError('All panelist comments must be filled before submitting.')
                minutes.outcome_snapshot = draft
                minutes.status, minutes.documenter_signed_at, minutes.documenter_signed_by = 'submitted', now, request.user
            elif self.action == 'sign-adviser':
                minutes.status, minutes.adviser_signed_at, minutes.adviser_signed_by = 'adviser_signed', now, request.user
            else:
                if minutes.outcome_snapshot != draft:
                    raise ValidationError('The recorded decision changed after signing.')
                # Reuse the authoritative verification transaction; only fully signed
                # minutes project results into appointment progress and clearance.
                appointment = demos.verify(appointment, actor=minutes.documenter_signed_by, from_minutes=True, data={
                    'request_id': str(uuid.uuid4()), 'review_token': demos.token(appointment),
                    'results': draft['results'], 'remarks': draft['remarks']})
                minutes.re_demo = appointment
                minutes.status, minutes.chairman_signed_at, minutes.chairman_signed_by = 'completed', now, request.user
                from django.core.files.base import ContentFile
                minutes.pdf_file.save(f're_demo_minutes_{minutes.pk}.pdf', ContentFile(generate_minutes_pdf(minutes)), save=False)
            minutes.save()
            self.notify(minutes, request.user)
        except (ValidationError, PermissionError) as exc:
            transaction.set_rollback(True)
            return Response({'detail': ' '.join(exc.messages) if isinstance(exc, ValidationError) else str(exc)}, status=400)
        return Response(DefenseMinutesSerializer(minutes, context={'request': request}).data)

    def notify(self, minutes, actor):
        from notifications.models import Notification, NotificationCategory
        appointment = minutes.re_demo
        if minutes.status == 'submitted':
            recipient = appointment.source.schedule.team.adviser
        elif minutes.status == 'adviser_signed':
            recipient = appointment.created_by
        else:
            recipient = appointment.documenter
        if recipient and recipient.is_active:
            workspace = 'admin' if recipient.role == 'admin' else 'documenter' if minutes.status == 'completed' else 'adviser'
            route = {'admin': '/admin/defense-board', 'adviser': '/faculty/defense-board', 'documenter': '/documenter'}[workspace]
            Notification.objects.create(recipient=recipient, sender=actor, workspace=workspace,
                category=NotificationCategory.MINUTES, title='Re-demo minutes ' + ('finalized' if minutes.status == 'completed' else 'ready for signature'),
                message=f'{minutes.team_name}: review the re-demo minutes.',
                action_route=(f'/documenter/minutes/{appointment.pk}?activity=re_demo' if workspace == 'documenter'
                    else f'{route}?re_demo={appointment.pk}'),
                action_payload={'activity_type': 're_demo', 're_demo_id': appointment.pk})
