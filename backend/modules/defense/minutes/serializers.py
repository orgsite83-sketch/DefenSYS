from rest_framework import serializers
from django.contrib.auth import get_user_model
from defense.scheduler.serializers import DefenseScheduleSerializer, display_name
from .models import DefenseMinutes, MinutesPanelistComment
from .services import roster_for_minutes

User = get_user_model()

class DocumenterAssignmentSerializer(DefenseScheduleSerializer):
    minutes_has_comments = serializers.SerializerMethodField()

    class Meta(DefenseScheduleSerializer.Meta):
        fields = [*DefenseScheduleSerializer.Meta.fields, 'minutes_has_comments']

    def get_minutes_has_comments(self, obj):
        try:
            return any(comment.comments.strip() for comment in obj.minutes.current_panelist_comments)
        except DefenseMinutes.DoesNotExist:
            return False


class MinutesPanelistCommentSerializer(serializers.ModelSerializer):
    class Meta:
        model = MinutesPanelistComment
        fields = [
            'id',
            'panelist',
            'guest_invitation',
            'external_evaluator',
            'panelist_name_snapshot',
            'panelist_role_snapshot',
            'comments',
            'display_order',
        ]
        read_only_fields = ['id', 'panelist', 'guest_invitation', 'external_evaluator', 'panelist_name_snapshot', 'panelist_role_snapshot', 'display_order']


class DefenseMinutesSerializer(serializers.ModelSerializer):
    re_demo_context = serializers.SerializerMethodField()
    decision_context = serializers.SerializerMethodField()
    official_outcome = serializers.SerializerMethodField()
    outcome_required = serializers.SerializerMethodField()
    revisions = serializers.SerializerMethodField()
    schedule = serializers.SerializerMethodField()
    panelist_comments = serializers.SerializerMethodField()
    documenter_signed_by_name = serializers.SerializerMethodField()
    adviser_signed_by_name = serializers.SerializerMethodField()
    chairman_signed_by_name = serializers.SerializerMethodField()

    class Meta:
        model = DefenseMinutes
        fields = [
            're_demo_context',
            'official_outcome', 'outcome_required', 'decision_context',
            'id',
            'revisions',
            'schedule',
            'team_name',
            'project_title',
            'adviser_name',
            'defense_stage_label',
            'defense_date',
            'defense_time',
            'room',
            'documenter_name',
            'status',
            'documenter_signed_at',
            'documenter_signed_by',
            'documenter_signed_by_name',
            'adviser_signed_at',
            'adviser_signed_by',
            'adviser_signed_by_name',
            'chairman_signed_at',
            'chairman_signed_by',
            'chairman_signed_by_name',
            'pdf_file',
            'panelist_comments',
            'created_at',
            'updated_at',
        ]
        read_only_fields = [
            'id', 'schedule', 'team_name', 'project_title', 'adviser_name',
            'defense_stage_label', 'defense_date', 'defense_time', 'room',
            'documenter_name', 'status', 'documenter_signed_at', 'documenter_signed_by',
            'adviser_signed_at', 'adviser_signed_by', 'chairman_signed_at', 'chairman_signed_by',
            'pdf_file', 'created_at', 'updated_at'
        ]

    def get_documenter_signed_by_name(self, obj):
        return display_name(obj.documenter_signed_by)

    def get_official_outcome(self, obj):
        if obj.re_demo_id:
            return None
        from grading.grades.deliberation import source_for, decision_payload
        return obj.outcome_snapshot or decision_payload(source_for(obj.schedule), public=True)

    def get_decision_context(self, obj):
        if obj.re_demo_id:
            return None
        from .decision import context
        return context(obj)

    def get_outcome_required(self, obj):
        if obj.re_demo_id:
            return False
        from grading.grades.outcome_rules import deliberation_policy
        return deliberation_policy(obj.schedule)

    def get_panelist_comments(self, obj):
        return MinutesPanelistCommentSerializer(obj.current_panelist_comments, many=True).data

    def get_revisions(self, obj):
        return [{'id': item.pk, 'reason': item.reason, 'created_at': item.created_at.isoformat(),
                 'snapshot': item.snapshot, 'pdf_url': item.pdf_file.url if item.pdf_file else None}
                for item in obj.revisions.all()]

    def get_adviser_signed_by_name(self, obj):
        return display_name(obj.adviser_signed_by)

    def get_chairman_signed_by_name(self, obj):
        return display_name(obj.chairman_signed_by)

    def get_schedule(self, obj):
        schedule = obj.source_schedule
        panelists = []
        for order, member in enumerate(roster_for_minutes(obj)):
            panelists.append({
                'id': member['panelist_id'],
                'guest_invitation_id': member['guest_invitation_id'],
                'name': member['name'],
                'is_chair': member['is_chair'],
                'is_external': member['is_external'],
                'order': order,
            })
        panelists.sort(key=lambda p: (not p['is_chair'], p.get('order') or 0))
        return {
            'id': obj.re_demo_id or schedule.id,
            'activity_type': 're_demo' if obj.re_demo_id else 'defense',
            'documenter': obj.re_demo.documenter_id if obj.re_demo_id else schedule.documenter_id,
            'team_adviser_id': schedule.team.adviser_id if (schedule.team and schedule.team.adviser) else None,
            'status': obj.re_demo.status if obj.re_demo_id else schedule.status,
            'panelists': panelists,
        }

    def get_re_demo_context(self, obj):
        if not obj.re_demo_id:
            return None
        from .redemo import draft_ready, require_available
        from defense.redemo.services import token, can_record, current_panel_feedback
        from django.core.exceptions import ValidationError
        appointment = obj.re_demo
        from .views import has_minutes_view_permission
        actor = getattr(self.context.get('request'), 'user', None)
        can_edit = bool(actor and can_record(appointment, actor) and obj.status == 'draft')
        if can_edit:
            try:
                require_available(appointment)
            except ValidationError:
                can_edit = False
        return {'appointment_id': appointment.pk, 'source_schedule_id': appointment.source.schedule_id,
            'can_edit': can_edit,
            'panel_feedback': current_panel_feedback(appointment),
            'can_view_original_minutes': bool(actor and has_minutes_view_permission(actor, appointment.source.schedule)
                and DefenseMinutes.objects.filter(schedule=appointment.source.schedule).exists()),
            'requirements': appointment.requirements, 'draft': obj.decision_draft or {'appointment_token': token(appointment)},
            'recorded': obj.outcome_snapshot, 'draft_ready': draft_ready(obj),
            'operation_state': appointment.operation_state}
