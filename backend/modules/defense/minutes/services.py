"""Build minutes from both institutional and external panel assignments."""
from django.db import transaction
from django.db.models import Q

from user_management.models import GuestPanelistCode
from .models import DefenseMinutes, MinutesPanelistComment


def minutes_panel_roster(schedule):
    """Guest access expiry/revocation does not erase a defense assignment."""
    assignments = sorted(schedule.panel_assignments.select_related('panelist').all(),
                         key=lambda item: (not item.is_chair, item.order, item.panelist.username))
    roster = []
    member_count = 1
    for assignment in assignments:
        role = 'Chair' if assignment.is_chair else f'Panel Member {member_count}'
        if not assignment.is_chair:
            member_count += 1
        roster.append({
            'panelist_id': assignment.panelist_id, 'guest_invitation_id': None,
            'name': assignment.panelist.get_full_name() or assignment.panelist.username,
            'role': role, 'is_chair': assignment.is_chair, 'is_external': False,
        })

    # Include older, single-defense codes as well as session invitations.
    invitations = GuestPanelistCode.objects.filter(
        Q(schedules=schedule) | Q(defense_schedule=schedule)
    ).distinct().order_by('guest_name', 'pk')
    seen = set()
    for invitation in invitations:
        identity = ('evaluator', invitation.evaluator_id) if invitation.evaluator_id else ('guest', invitation.pk)
        if identity in seen:
            continue
        seen.add(identity)
        roster.append({
            'panelist_id': None, 'guest_invitation_id': invitation.pk,
            'name': invitation.guest_name, 'role': 'External Panelist',
            'is_chair': False, 'is_external': True,
        })
    return roster


def missing_panelist_comments(minutes, comments):
    """Return unsaved sections, also usable by the read-only draft preview."""
    faculty_ids = {comment.panelist_id for comment in comments if comment.panelist_id is not None}
    guest_ids = {comment.guest_invitation_id for comment in comments if comment.guest_invitation_id is not None}
    missing = []
    external_ids = {row.external_evaluator_id for row in comments if row.external_evaluator_id is not None}
    for order, member in enumerate(roster_for_minutes(minutes)):
        if ((member['panelist_id'] is not None and member['panelist_id'] in faculty_ids)
                or (member['guest_invitation_id'] is not None and member['guest_invitation_id'] in guest_ids)
                or (member.get('external_evaluator_id') in external_ids)):
            continue
        missing.append(MinutesPanelistComment(
            minutes=minutes, panelist_id=member['panelist_id'], guest_invitation_id=member['guest_invitation_id'],
            external_evaluator_id=member.get('external_evaluator_id'),
            panelist_name_snapshot=member['name'], panelist_role_snapshot=member['role'], display_order=order,
        ))
    return missing


def roster_for_minutes(minutes):
    if not minutes.re_demo_id:
        return minutes_panel_roster(minutes.schedule)
    appointment = minutes.re_demo
    people = sorted(appointment.panelists.all(), key=lambda person: (person.pk != appointment.chair_id, person.pk))
    roster = [{'panelist_id': person.pk, 'guest_invitation_id': None,
        'name': person.get_full_name() or person.username,
        'role': 'Chair' if person.pk == appointment.chair_id else 'Panel Member',
        'is_chair': person.pk == appointment.chair_id, 'is_external': False} for person in people]
    from user_management.models import ExternalEvaluator
    roster.extend({'panelist_id': None, 'guest_invitation_id': None, 'external_evaluator_id': person.pk, 'name': person.name,
        'role': 'External Panelist', 'is_chair': False, 'is_external': True}
        for person in ExternalEvaluator.objects.filter(pk__in=appointment.external_ids).order_by('pk'))
    return roster


@transaction.atomic
def sync_panelist_comments(minutes):
    """Add missing draft sections without overwriting comments or signed records."""
    locked = DefenseMinutes.objects.select_for_update().get(pk=minutes.pk)
    if locked.status != DefenseMinutes.STATUS_DRAFT or locked.pdf_file or locked.documenter_signed_at:
        return
    missing = missing_panelist_comments(minutes, list(locked.panelist_comments.all()))
    if missing:
        MinutesPanelistComment.objects.bulk_create(missing)
        getattr(minutes, '_prefetched_objects_cache', {}).pop('panelist_comments', None)
