"""Reviewed PIT event preparation using the existing roster locks and receipts.

The replacement preview is the ordinary current-roster preview, embedded in a
single signed preparation. Applying it and opening leader tasks share the outer
transaction; a failure at either step rolls back the complete operation.
"""
from uuid import uuid4

from django.core import signing
from rest_framework.exceptions import ValidationError

from .models import PITEventRoster
from . import roster_workspace as service


def require_available(term, year, section, event):
    if not event or service.event_in_use(event, section):
        raise ValidationError('Choose an unprepared event. Saved event teams are protected.')
    resolved = service.resolve(term.pk, year, event.pk).get(section, {})
    if resolved.get('source') == 'custom':
        raise ValidationError('This event has its own roster. Prepare its saved teams through roster management.')
    if resolved.get('needs_selection'):
        raise ValidationError('Ask your PIT lead to review the current teams before preparing this event.')


def preview(user, data, term, year, section, event):
    require_available(term, year, section, event)
    before = service.fingerprint(term, year, section)
    choice = data.get('choice')
    replacement = None
    if choice == 'current':
        rows = service.team_rows(term, year, section)
        if not rows:
            raise ValidationError('Create current section teams before preparing this event.')
        checked = [{**r, 'member_ids': [m['id'] for m in r['members']], 'section': section} for r in rows]
        service.validate_rows(term, year, section, checked, event)
        event_rows = {r['id']: r for r in service.team_rows(term, year, section, event)}
        proposed = []
        for row in rows:
            # An unused default binding can still refer to an earlier revision;
            # the reviewed choice explicitly uses today's CURRENT membership.
            fallback = {**row, 'project_choice': 'new' if event.project_setup_policy == 'new'
                        or not row['carry_title'] else 'continue'}
            proposed.append(event_rows.get(row['id'], fallback))
        rows = service.project_selection(proposed, {})
        enrolled = set(service.StudentAcademicRecord.objects.filter(semester=term, year_level=year,
            section=section, student__is_active=True, student__role='student').values_list('student_id', flat=True))
        omitted = len(enrolled - {m['id'] for r in rows for m in r['members']})
        summary = {}
    elif choice == 'replace':
        operation = data.get('replacement_operation')
        if operation not in ('import', 'generate'):
            raise ValidationError('Import teams or group the class list to create different teams.')
        # The inner review always replaces CURRENT teams, never just this event.
        summary = service.prepare(user, {**data, 'event_id': None, 'operation': operation})
        replacement = summary['preview_token']
        rows = summary['teams']
        service.validate_rows(term, year, section, rows, event, allow_unassigned=operation == 'import')
        omitted = summary['omitted_student_count']
    else:
        raise ValidationError('Choose current teams or create different teams.')
    if before != service.fingerprint(term, year, section):
        raise ValidationError('The roster changed. Review event preparation again.')
    # Exclude all protected/custom events from the affected-default summary.
    affected, preserved = [], []
    for candidate in service.PitEventGradingConfig.objects.filter(semester=term, year_level=year):
        resolved = service.resolve(term.pk, year, candidate.pk).get(section, {})
        follows = (not service.event_in_use(candidate, section) and resolved.get('source') == 'current'
                   and not PITEventRoster.objects.filter(event=candidate, section=section).exists())
        (affected if candidate.pk == event.pk or choice == 'replace' and follows else preserved).append(candidate.event_name)
    payload = {'year_level': year, 'section': section, 'workspace': data.get('workspace'),
               'event_id': event.pk, 'operation': 'prepare_event', 'choice': choice,
               'replacement_operation': data.get('replacement_operation') if choice == 'replace' else None}
    state = {'actor': user.pk, 'data': payload, 'rows': rows, 'replacement_token': replacement,
             'fingerprint': before, 'nonce': uuid4().hex,
             'current_revision': service.resolve(term.pk, year).get(section, {}).get('revision'),
             'affected_events': affected, 'preserved_events': preserved}
    return {**summary, 'preview_token': signing.dumps(state, salt=service.SALT, compress=True),
            'operation': 'prepare_event', 'choice': choice, 'event_setup': True,
            'target': event.event_name, 'teams': rows, 'team_count': len(rows),
            'student_count': len({m['id'] for r in rows for m in r['members']}),
            'omitted_student_count': omitted, 'concept_enabled': bool(event.concept_config.get('enabled')),
            'required_count': event.concept_config.get('required_count', 3),
            'affected_events': affected, 'preserved_events': preserved,
            'confirmation': 'Use current teams & prepare event' if choice == 'current' else 'Save teams & use for event'}


def apply(request, state, term, year, section, event, receipt_key, leader_overrides=None):
    # Called after the ordinary apply service has locked scope and members,
    # checked authorization, receipt and the full signed fingerprint.
    require_available(term, year, section, event)
    if state['data']['choice'] == 'replace':
        replacement = service.apply(request, state['replacement_token'], leader_overrides=leader_overrides)
    else:
        if leader_overrides:
            raise ValidationError('Change leaders through a reviewed new-team generation.')
        replacement = {'created_count': 0}
    rows = service.team_rows(term, year, section)
    ids = [r['id'] for r in rows]
    if not ids:
        raise ValidationError('There are no current teams to prepare.')
    # An existing unstarted default binding is refreshed explicitly. Custom
    # bindings were rejected above, and all started bindings are protected.
    binding = PITEventRoster.objects.select_for_update().filter(event=event, section=section).first()
    if binding:
        binding.teams.set(ids)
        binding.revision += 1
        binding.save(update_fields=['revision'])
    event_rows = service.team_rows(term, year, section, event)
    # An imported title is a declaration for these fresh groups, not an old
    # project's approval. Retain it as a proposal seed even for a new-project
    # event. Missing imported titles still take the normal new-project path.
    options = {'project_mode': 'continue'} if state['data'].get('replacement_operation') == 'import' else {}
    choices = service.project_selection(event_rows, options)
    prepared = {'data': {'team_ids': ids, 'team_modes': {str(r['id']): r['project_mode'] for r in choices},
                         'preserve_confirmed': True, 'confirmed_team_ids': [r['id'] for r in rows if r['confirmed']]},
                'preparation_result': {'operation': 'prepare_event', 'choice': state['data']['choice'],
                    'created_count': replacement['created_count'], 'team_ids': ids,
                    'before_current_revision': state['current_revision'],
                    'current_revision': service.resolve(term.pk, year).get(section, {}).get('revision'),
                    'review_fingerprint': state['fingerprint'],
                    'affected_events': state['affected_events'], 'preserved_events': state['preserved_events']}}
    return service.apply_event_projects(request, prepared, term, year, section, event, receipt_key)
