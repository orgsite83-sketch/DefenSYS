from defensys_backend.read_projection import ReadAPIView as APIView
from rest_framework.response import Response
from rest_framework import status
from rest_framework.permissions import IsAuthenticated
from django.utils import timezone
from django.db import transaction
from django.http import HttpResponse
from django.shortcuts import get_object_or_404
from django.contrib.auth import get_user_model

from user_management.permissions import IsFacultyRole
from defense.scheduler.serializers import schedule_queryset
from defense.scheduler.models import DefenseSchedule, SchedulePanelist
from notifications.models import Notification, NotificationCategory
from notifications.actions import minutes_action_route
from .models import DefenseMinutes, MinutesPanelistComment
from .serializers import DocumenterAssignmentSerializer, DefenseMinutesSerializer
from .pdf_generator import generate_minutes_pdf
from .services import minutes_panel_roster, sync_panelist_comments

User = get_user_model()

class MyDocumenterAssignmentsView(APIView):
    permission_classes = [IsAuthenticated, IsFacultyRole]

    def get(self, request):
        schedules = (
            schedule_queryset()
            .filter(documenter=request.user, scope=DefenseSchedule.SCOPE_CAPSTONE)
            .select_related('minutes')
            .prefetch_related('minutes__panelist_comments')
            .order_by('scheduled_date', 'start_time', 'pk')
        )
        serializer = DocumenterAssignmentSerializer(schedules, many=True)
        from defense.redemo import services as demos
        appointments = demos.visible(request.user).filter(documenter=request.user)
        rows = []
        for appointment in appointments:
            item = demos.serialize(appointment, request.user)
            rows.append({**item, 'activity_type': 're_demo',
                'defense_stage_label': f"Re-demo · {item['stage_label']}",
                'project_title': appointment.source.schedule.project_title_snapshot or
                    appointment.source.schedule.team.project_title or '',
                'minutes_status': item['minutes_status']})
        return Response([*serializer.data, *rows])


def has_minutes_view_permission(user, schedule):
    if not user or not user.is_authenticated:
        return False
    if getattr(user, 'role', None) == 'student':
        return False
    from authentication_access_control.scopes import is_admin_user, visible_schedules_for
    if getattr(user, '_workspace', ''):
        return visible_schedules_for(user).filter(pk=schedule.pk).exists()
    if is_admin_user(user):
        return True
    if schedule.documenter == user:
        return True
    if schedule.team and schedule.team.adviser == user:
        return True
    if SchedulePanelist.objects.filter(schedule=schedule, panelist=user).exists():
        return True
    return False


class MinutesDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, schedule_id):
        # Fast path: Try fetching existing DefenseMinutes in a single query with all pre-loaded relations
        minutes = (
            DefenseMinutes.objects
            .select_related(
                'schedule', 'schedule__team', 'schedule__team__adviser',
                'schedule__defense_stage', 'schedule__documenter',
                'documenter_signed_by', 'adviser_signed_by', 'chairman_signed_by'
            )
            .prefetch_related(
                'panelist_comments', 'schedule__panel_assignments',
                'schedule__panel_assignments__panelist'
            )
            .filter(schedule_id=schedule_id)
            .first()
        )

        if minutes:
            schedule = minutes.schedule
            if schedule.scope != DefenseSchedule.SCOPE_CAPSTONE:
                return Response(
                    {"detail": "Minutes are only available for Capstone defense schedules."},
                    status=status.HTTP_400_BAD_REQUEST
                )
            if not has_minutes_view_permission(request.user, schedule):
                return Response(
                    {"detail": "You do not have permission to view the minutes for this defense schedule."},
                    status=status.HTTP_403_FORBIDDEN
                )
            sync_panelist_comments(minutes)
            serializer = DefenseMinutesSerializer(minutes)
            return Response(serializer.data)

        # Fallback path: Minutes do not exist yet for this schedule
        schedule = get_object_or_404(
            DefenseSchedule.objects.select_related('team', 'team__adviser', 'defense_stage', 'documenter'),
            pk=schedule_id,
        )

        if schedule.scope != DefenseSchedule.SCOPE_CAPSTONE:
            return Response(
                {"detail": "Minutes are only available for Capstone defense schedules."},
                status=status.HTTP_400_BAD_REQUEST
            )

        if not has_minutes_view_permission(request.user, schedule):
            return Response(
                {"detail": "You do not have permission to view the minutes for this defense schedule."},
                status=status.HTTP_403_FORBIDDEN
            )

        if schedule.status == DefenseSchedule.STATUS_CANCELLED:
            return Response(
                {"detail": "No minutes exist for this cancelled defense schedule."},
                status=status.HTTP_404_NOT_FOUND
            )

        if not schedule.requires_minutes and not schedule.documenter_id:
            return Response({'detail': 'Minutes are not required for this session.'}, status=400)

        with transaction.atomic():
            # Re-check inside transaction to avoid race condition
            minutes = DefenseMinutes.objects.filter(schedule=schedule).first()
            if not minutes:
                team_name = schedule.team.name if schedule.team else ''
                project_title = schedule.team.project_title if schedule.team else ''
                adviser_name = schedule.team.adviser.get_full_name() if (schedule.team and schedule.team.adviser) else ''
                defense_stage_label = schedule.defense_stage.label if schedule.defense_stage else ''
                documenter_name = schedule.documenter.get_full_name() if schedule.documenter else ''

                minutes = DefenseMinutes.objects.create(
                    schedule=schedule,
                    team_name=team_name,
                    project_title=project_title,
                    adviser_name=adviser_name,
                    defense_stage_label=defense_stage_label,
                    defense_date=schedule.scheduled_date,
                    defense_time=schedule.start_time,
                    room=schedule.room,
                    documenter_name=documenter_name,
                    status=DefenseMinutes.STATUS_DRAFT,
                )

            sync_panelist_comments(minutes)

        # Refresh and serialize newly created minutes
        minutes = (
            DefenseMinutes.objects
            .select_related('schedule', 'schedule__team', 'schedule__team__adviser',
                            'schedule__defense_stage', 'schedule__documenter',
                            'documenter_signed_by', 'adviser_signed_by', 'chairman_signed_by')
            .prefetch_related('panelist_comments', 'schedule__panel_assignments',
                              'schedule__panel_assignments__panelist')
            .get(pk=minutes.pk)
        )
        serializer = DefenseMinutesSerializer(minutes)
        return Response(serializer.data)

    @transaction.atomic
    def patch(self, request, schedule_id):
        schedule = get_object_or_404(DefenseSchedule, pk=schedule_id)
        from student_teams.models import StudentTeam
        StudentTeam.objects.select_for_update().get(pk=schedule.team_id)
        schedule = DefenseSchedule.objects.select_for_update().get(pk=schedule.pk)
        
        if schedule.scope != DefenseSchedule.SCOPE_CAPSTONE:
            return Response(
                {"detail": "Minutes are only available for Capstone defense schedules."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        if schedule.status == DefenseSchedule.STATUS_CANCELLED:
            return Response(
                {"detail": "Cannot modify comments for a cancelled defense schedule."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        # Only the assigned documenter can edit the draft comments
        if schedule.documenter != request.user:
            return Response(
                {"detail": "Only the assigned documenter can edit draft comments."},
                status=status.HTTP_403_FORBIDDEN
            )
            
        minutes = get_object_or_404(DefenseMinutes.objects.select_for_update(), schedule=schedule)
        
        if minutes.status != DefenseMinutes.STATUS_DRAFT:
            return Response(
                {"detail": "Cannot modify comments for minutes that are not in Draft status."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        comments_data = request.data
        if isinstance(comments_data, dict):
            if 'decision_draft' in comments_data:
                from grading.grades.outcome_rules import documenter_policy
                from .decision import validate_draft
                from grading.grades.deliberation import source_for
                if not documenter_policy(schedule) or source_for(schedule):
                    return Response({'detail': 'This hearing retains its recorded outcome. Use the correction process.'}, status=400)
                try:
                    draft = validate_draft(comments_data['decision_draft'])
                except Exception as exc:
                    from django.core.exceptions import ValidationError
                    if not isinstance(exc, ValidationError):
                        raise
                    return Response({'detail': ' '.join(exc.messages)}, status=400)
            else:
                draft = None
            comments_data = comments_data.get('comments', [])
        else:
            draft = None
            
        if not isinstance(comments_data, list) or any(not isinstance(row, dict) or
                not isinstance(row.get('comments', ''), str) for row in comments_data):
            return Response(
                {"detail": "Expected a list of comment updates."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        active_comment_ids = {comment.pk for comment in minutes.current_panelist_comments}
        if any(c_data.get('id') is not None and c_data.get('id') not in active_comment_ids for c_data in comments_data):
            return Response({'detail': 'The panel assignment changed. Refresh the minutes before saving.'},
                status=status.HTTP_400_BAD_REQUEST)
        with transaction.atomic():
            if draft is not None:
                minutes.decision_draft = draft
                minutes.save(update_fields=['decision_draft', 'updated_at'])
            for c_data in comments_data:
                comment_id = c_data.get('id')
                text = c_data.get('comments', '')
                if comment_id is not None:
                    # Update comment that belongs to this minutes
                    MinutesPanelistComment.objects.filter(id=comment_id, minutes=minutes).update(
                        comments=text,
                        updated_at=timezone.now()
                    )
                    
        # Return serialized updated minutes
        minutes = DefenseMinutes.objects.prefetch_related('panelist_comments').get(pk=minutes.pk)
        serializer = DefenseMinutesSerializer(minutes)
        return Response(serializer.data)


class MinutesSubmitView(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, schedule_id):
        schedule = get_object_or_404(DefenseSchedule, pk=schedule_id)
        from student_teams.models import StudentTeam
        StudentTeam.objects.select_for_update().get(pk=schedule.team_id)
        schedule = DefenseSchedule.objects.select_for_update().get(pk=schedule.pk)
        
        if schedule.scope != DefenseSchedule.SCOPE_CAPSTONE:
            return Response(
                {"detail": "Minutes are only available for Capstone defense schedules."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        if schedule.status == DefenseSchedule.STATUS_CANCELLED:
            return Response(
                {"detail": "Cannot submit minutes for a cancelled defense schedule."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        # Only the assigned documenter can submit
        if schedule.documenter != request.user:
            return Response(
                {"detail": "Only the assigned documenter can submit the minutes."},
                status=status.HTTP_403_FORBIDDEN
            )
            
        minutes = get_object_or_404(DefenseMinutes.objects.select_for_update(), schedule=schedule)
        
        if minutes.status != DefenseMinutes.STATUS_DRAFT:
            return Response(
                {"detail": "Only draft minutes can be submitted."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        # Check e-signature
        if not request.user.e_signature:
            return Response(
                {"detail": "Please upload your e-signature first."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        # Check all comments are non-empty
        sync_panelist_comments(minutes)
        comments = minutes.current_panelist_comments
        assigned_ids = set(schedule.panel_assignments.values_list('panelist_id', flat=True))
        guest_ids = {member['guest_invitation_id'] for member in minutes_panel_roster(schedule)
                     if member['guest_invitation_id'] is not None}
        if (assigned_ids - {comment.panelist_id for comment in comments}
                or guest_ids - {comment.guest_invitation_id for comment in comments}):
            return Response({'detail': 'Record comments for every currently assigned panelist before submitting.'},
                status=status.HTTP_400_BAD_REQUEST)
        for comment in comments:
            if not comment.comments or not comment.comments.strip():
                return Response(
                    {"detail": "All panelist comments must be filled before submitting."},
                    status=status.HTTP_400_BAD_REQUEST
                )
                
        with transaction.atomic():
            minutes.status = DefenseMinutes.STATUS_SUBMITTED
            from .outcome import require_review
            try:
                # Validate the draft before its status changes in memory.
                minutes.status = DefenseMinutes.STATUS_DRAFT
                from grading.grades.outcome_rules import documenter_policy
                from grading.grades.deliberation import source_for
                if documenter_policy(schedule) and not source_for(schedule):
                    from .decision import record_on_submission
                    record_on_submission(minutes, request.user, request.data.get('review_token'))
                else:
                    require_review(minutes, request.data.get('review_token'), freeze=True)
            except Exception as exc:
                from django.core.exceptions import ValidationError
                if not isinstance(exc, ValidationError):
                    raise
                transaction.set_rollback(True)
                return Response({'detail': ' '.join(exc.messages)}, status=400)
            minutes.status = DefenseMinutes.STATUS_SUBMITTED
            minutes.documenter_signed_at = timezone.now()
            minutes.documenter_signed_by = request.user
            minutes.save()
            
            # Send notification to Adviser
            adviser = schedule.team.adviser if (schedule.team and schedule.team.adviser) else None
            if adviser:
                stage_label = minutes.defense_stage_label or 'defense'
                Notification.objects.create(
                    recipient=adviser,
                    sender=request.user,
                    title="Minutes Ready for Review",
                    message=f"The minutes for {minutes.team_name}'s {stage_label} defense are ready for your review and signature",
                    workspace='admin' if adviser.role == 'admin' else 'adviser',
                    category=NotificationCategory.MINUTES,
                    priority='HIGH',
                    action_route=minutes_action_route(schedule, 'admin' if adviser.role == 'admin' else 'adviser'),
                    action_payload={'schedule_id': schedule.pk, 'action_kind': 'minutes_adviser'},
                )
                
        serializer = DefenseMinutesSerializer(minutes)
        return Response(serializer.data)


class MinutesDecisionCorrectionView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request, schedule_id):
        schedule = get_object_or_404(DefenseSchedule, pk=schedule_id)
        from grading.grades.outcome_rules import documenter_policy
        if not documenter_policy(schedule) or schedule.documenter_id != request.user.pk:
            return Response({'detail': 'Only the assigned documenter can request this outcome correction.'}, status=403)
        from .decision import grade_for
        from grading.grades.corrections import request_correction
        from grading.grades.views import CorrectionActionSerializer
        minutes = get_object_or_404(DefenseMinutes, schedule=schedule)
        grade = grade_for(minutes)
        if grade is None:
            return Response({'detail': 'This hearing has no current assessment.'}, status=400)
        data = CorrectionActionSerializer(data=request.data)
        data.is_valid(raise_exception=True)
        values = data.validated_data
        if values['action'] != 'request' or set(values.get('changes', {})) != {'panel_decision'}:
            return Response({'detail': 'Request one panel outcome correction for administrator review.'}, status=400)
        if grade.corrections.filter(status='pending', changes__has_key='panel_decision').exists():
            return Response({'detail': 'An outcome correction is already awaiting review.'}, status=400)
        return Response(request_correction(grade.pk, request.user, values, request=request))


class MinutesSignAdviserView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request, schedule_id):
        schedule = get_object_or_404(DefenseSchedule, pk=schedule_id)
        
        if schedule.scope != DefenseSchedule.SCOPE_CAPSTONE:
            return Response(
                {"detail": "Minutes are only available for Capstone defense schedules."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        if schedule.status == DefenseSchedule.STATUS_CANCELLED:
            return Response(
                {"detail": "Cannot sign minutes for a cancelled defense schedule."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        # Only the team's adviser can sign
        from authentication_access_control.workspace_roles import is_adviser
        if not schedule.team or not is_adviser(request.user, schedule.team):
            return Response(
                {"detail": "Only the team's adviser can sign these minutes."},
                status=status.HTTP_403_FORBIDDEN
            )
            
        minutes = get_object_or_404(DefenseMinutes, schedule=schedule)
        
        if minutes.status != DefenseMinutes.STATUS_SUBMITTED:
            return Response(
                {"detail": "Minutes are not ready for adviser signature."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        # Check e-signature
        if not request.user.e_signature:
            return Response(
                {"detail": "Please upload your e-signature first."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        with transaction.atomic():
            minutes.status = DefenseMinutes.STATUS_ADVISER_SIGNED
            from .outcome import require_review
            try:
                require_review(minutes, request.data.get('review_token'))
            except Exception as exc:
                from django.core.exceptions import ValidationError
                if not isinstance(exc, ValidationError):
                    raise
                return Response({'detail': ' '.join(exc.messages)}, status=400)
            minutes.adviser_signed_at = timezone.now()
            minutes.adviser_signed_by = request.user
            minutes.save()
            
            # Send notification to Chairman (Admin who created it, or fallback)
            recipient = schedule.created_by
            if not (recipient and getattr(recipient, 'role', None) == 'admin' and recipient.is_active):
                recipient = User.objects.filter(role='admin', is_active=True).first()
                
            if recipient:
                stage_label = minutes.defense_stage_label or 'defense'
                Notification.objects.create(
                    recipient=recipient,
                    sender=request.user,
                    title="Minutes Awaiting Final Signature",
                    message=f"The minutes for {minutes.team_name}'s {stage_label} defense have been reviewed by the adviser and await your signature",
                    category=NotificationCategory.MINUTES,
                    workspace='admin',
                    priority='HIGH',
                    action_route=minutes_action_route(schedule, 'admin'),
                    action_payload={'schedule_id': schedule.pk, 'action_kind': 'minutes_chairman'},
                )
                
        serializer = DefenseMinutesSerializer(minutes)
        return Response(serializer.data)


class MinutesSignChairmanView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request, schedule_id):
        # Only administrators can sign as Chairman
        from authentication_access_control.scopes import is_admin_user
        if not is_admin_user(request.user):
            return Response(
                {"detail": "Only administrators can sign as Chairman."},
                status=status.HTTP_403_FORBIDDEN
            )
            
        schedule = get_object_or_404(DefenseSchedule, pk=schedule_id)
        
        if schedule.scope != DefenseSchedule.SCOPE_CAPSTONE:
            return Response(
                {"detail": "Minutes are only available for Capstone defense schedules."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        if schedule.status == DefenseSchedule.STATUS_CANCELLED:
            return Response(
                {"detail": "Cannot sign minutes for a cancelled defense schedule."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        minutes = get_object_or_404(DefenseMinutes, schedule=schedule)
        
        if minutes.status != DefenseMinutes.STATUS_ADVISER_SIGNED:
            return Response(
                {"detail": "Minutes are not ready for chairman signature."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        # Check e-signature
        if not request.user.e_signature:
            return Response(
                {"detail": "Please upload your e-signature first."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        with transaction.atomic():
            minutes.status = DefenseMinutes.STATUS_COMPLETED
            from .outcome import require_review
            try:
                require_review(minutes, request.data.get('review_token'))
            except Exception as exc:
                from django.core.exceptions import ValidationError
                if not isinstance(exc, ValidationError):
                    raise
                return Response({'detail': ' '.join(exc.messages)}, status=400)
            minutes.chairman_signed_at = timezone.now()
            minutes.chairman_signed_by = request.user
            
            # Generate the PDF
            from django.core.files.base import ContentFile
            pdf_bytes = generate_minutes_pdf(minutes)
            minutes.pdf_file.save(f"minutes_{minutes.id}.pdf", ContentFile(pdf_bytes), save=False)
            
            minutes.save()
            
            # Send notification to Documenter
            documenter = schedule.documenter
            if documenter:
                stage_label = minutes.defense_stage_label or 'defense'
                Notification.objects.create(
                    recipient=documenter,
                    sender=request.user,
                    title="Minutes Finalized",
                    message=f"The minutes for {minutes.team_name}'s {stage_label} defense have been finalized with all signatures",
                    category=NotificationCategory.MINUTES,
                    workspace='admin' if documenter.role == 'admin' else 'documenter',
                    action_route=minutes_action_route(schedule, 'admin' if documenter.role == 'admin' else 'documenter'),
                    action_payload={'schedule_id': schedule.pk, 'action_kind': 'minutes_finalized'},
                )
                
        serializer = DefenseMinutesSerializer(minutes)
        return Response(serializer.data)


class MinutesPdfView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, schedule_id):
        schedule = get_object_or_404(DefenseSchedule, pk=schedule_id)
        
        if schedule.scope != DefenseSchedule.SCOPE_CAPSTONE:
            return Response(
                {"detail": "Minutes are only available for Capstone defense schedules."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        team_member = bool(schedule.team and (
            schedule.team.leader_id == request.user.pk
            or schedule.team.memberships.filter(student=request.user).exists()
        ))
        if not has_minutes_view_permission(request.user, schedule) and not team_member:
            return Response(
                {"detail": "You do not have permission to download the minutes for this defense schedule."},
                status=status.HTTP_403_FORBIDDEN
            )
        if getattr(request.user, 'role', None) == 'student':
            from grading.grades.outcome_rules import deliberation_policy
            from grading.grades.dissemination import latest_release
            if deliberation_policy(schedule) and not latest_release(schedule.pk, actor=request.user):
                return Response({'detail': 'The official outcome has not been released.'}, status=403)
            
        minutes = get_object_or_404(DefenseMinutes, schedule=schedule)
        revision_id = request.query_params.get('revision_id')
        pdf_file = minutes.pdf_file
        pdf_outcome = minutes.outcome_snapshot
        if revision_id is not None:
            from .models import DefenseMinutesRevision
            try:
                revision_id = int(revision_id)
            except (ValueError, TypeError):
                return Response({'detail': 'Invalid minutes revision.'}, status=400)
            revision = get_object_or_404(DefenseMinutesRevision, pk=revision_id, minutes=minutes)
            pdf_file = revision.pdf_file
            pdf_outcome = revision.snapshot.get('outcome_snapshot')
        if getattr(request.user, 'role', None) == 'student' and deliberation_policy(schedule):
            from grading.grades.dissemination_models import OutcomeRelease
            if not pdf_outcome or not OutcomeRelease.objects.filter(control__schedule=schedule,
                    recipient_ids__contains=[request.user.pk],
                    snapshot__panel_decision__id=pdf_outcome.get('id'),
                    snapshot__panel_decision__revision=pdf_outcome.get('revision')).exists():
                return Response({'detail': 'This minutes decision version has not been released.'}, status=403)
        
        if (revision_id is None and minutes.status != DefenseMinutes.STATUS_COMPLETED) or not pdf_file:
            return Response(
                {"detail": "Minutes PDF has not been generated yet."},
                status=status.HTTP_400_BAD_REQUEST
            )
            
        # Return response with file data
        try:
            pdf_data = pdf_file.read()
            response = HttpResponse(pdf_data, content_type='application/pdf')
            # Format filename safely
            safe_team = (minutes.team_name or 'team').replace(' ', '_')
            safe_stage = (minutes.defense_stage_label or 'defense').replace(' ', '_')
            response['Content-Disposition'] = f'attachment; filename="minutes_{safe_team}_{safe_stage}.pdf"'
            return response
        except Exception as e:
            return Response(
                {"detail": f"Failed to retrieve PDF file: {str(e)}"},
                status=status.HTTP_500_INTERNAL_SERVER_ERROR
            )


class MinutesPreviewView(APIView):
    """Read-only rendering; never signs or stores a preview as an official PDF."""
    permission_classes = [IsAuthenticated]

    def get(self, request, schedule_id):
        schedule = get_object_or_404(DefenseSchedule, pk=schedule_id)
        if not has_minutes_view_permission(request.user, schedule):
            return Response({'detail': 'You cannot preview minutes for this defense.'}, status=403)
        minutes = DefenseMinutes.objects.select_related(
            'schedule__team', 'documenter_signed_by', 'adviser_signed_by', 'chairman_signed_by',
        ).prefetch_related('panelist_comments').filter(schedule=schedule).first()
        if minutes is None:
            return Response({'detail': 'Minutes have not been prepared yet.'}, status=404)
        from .outcome import for_minutes, review_token
        # Bind rendering and its token to one decision snapshot. A decision
        # changed during PDF generation must require another review.
        minutes._preview_outcome = for_minutes(minutes)
        reviewed_token = review_token(minutes)
        if minutes.status == DefenseMinutes.STATUS_COMPLETED and minutes.pdf_file:
            response = MinutesPdfView().get(request, schedule_id)
        else:
            response = HttpResponse(generate_minutes_pdf(minutes, draft=True), content_type='application/pdf')
            response['Content-Disposition'] = 'inline; filename="minutes_preview.pdf"'
        # Review actions must reflect this PDF's record, not an older board row.
        response['X-Minutes-Status'] = minutes.status
        response['X-Minutes-Review-Token'] = reviewed_token
        response['Cache-Control'] = 'no-store'
        return response
