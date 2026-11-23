from xml.sax.saxutils import escape
from reportlab.lib.units import inch
from reports.pdf_builder import DefensysPdfReportBuilder
from reports.pdf_styles import defensys_table_style
from .models import DefenseMinutes
from .services import missing_panelist_comments


def generate_minutes_pdf(minutes, signatories=None, include_signatures=True, draft=False):
    """
    Generates an official USTP DIT PDF for the completed defense minutes matching Minutes-Defense-TEMPLATE.pdf.

    Args:
        minutes: DefenseMinutes object
        signatories: list of custom signers
        include_signatures: bool

    Returns:
        bytes: PDF content
    """
    builder = DefensysPdfReportBuilder(
        title=f"{minutes.defense_stage_label or 'Defense'} Minutes of Team",
        subtitle=f"[{minutes.team_name or 'Student Team'}]",
        generated_by=minutes.documenter_name or 'Defense Documenter',
        show_sidebar=True,
    )

    # 1. Official Header Banner & Document Title
    builder.add_header()
    if draft:
        builder.add_alert_box('DRAFT PREVIEW', 'For review only. This document is awaiting the required signatures.', level='warning')

    # 2. Defense Information Metadata Grid
    def format_time(t):
        if not t:
            return 'N/A'
        if isinstance(t, str):
            return t
        return t.strftime('%I:%M %p')

    def format_date(d):
        if not d:
            return 'N/A'
        if isinstance(d, str):
            return d
        return d.strftime('%B %d, %Y')

    comments = list(minutes.current_panelist_comments)
    if draft and minutes.status == DefenseMinutes.STATUS_DRAFT and not minutes.documenter_signed_at and not minutes.pdf_file:
        comments.extend(missing_panelist_comments(minutes, comments))
    comments.sort(key=lambda comment: (comment.display_order, comment.pk or 0))
    panelists_str = ', '.join(
        [f"{c.panelist_name_snapshot} ({c.panelist_role_snapshot})" for c in comments]
    ) or 'N/A'

    team = minutes.source_schedule.team
    students = {m.student_id: m.student for m in team.memberships.select_related('student').all()}
    if team.leader_id:
        students.setdefault(team.leader_id, team.leader)
    proponents = [u.get_full_name() or u.username for u in students.values()]
    metadata_rows = [
        ("Project Title", escape(minutes.project_title or 'N/A')),
        ("Date of Defense", format_date(minutes.defense_date)),
        ("Time of Defense", format_time(minutes.defense_time)),
        ("Defense Room / Venue", minutes.room or 'N/A'),
        ("Proponents of Study", '<br/>'.join(escape(name) for name in proponents) or 'Not recorded'),
        ("Capstone Adviser", minutes.adviser_name or 'N/A'),
        ("Panel Members", escape(panelists_str)),
    ]
    builder.add_metadata_grid(metadata_rows)

    from .outcome import for_minutes
    from grading.grades.outcome_rules import deliberation_policy, documenter_policy
    from grading.grades.deliberation import source_for
    official = for_minutes(minutes)
    if minutes.re_demo_id:
        builder.add_section_header('RE-DEMO PANEL DECISION')
        builder.add_metadata_grid([('Original defense', str(minutes.source_schedule.scheduled_date)),
            ('Panel chair', escape(minutes.re_demo.chair.get_full_name() or minutes.re_demo.chair.username))])
        recorded = minutes.outcome_snapshot or minutes.decision_draft
        results = {row['requirement_id']: row['status'] for row in recorded.get('results', [])}
        labels = {'satisfied': 'Satisfied', 'needs_work': 'Needs further demonstration'}
        builder.add_metadata_grid([(escape(row['text']), labels.get(results.get(row['id']), 'Not recorded'))
            for row in minutes.re_demo.requirements], split_in_row=True)
        if recorded.get('remarks'):
            builder.add_subsection_header('Panel remarks')
            builder.add_paragraph(escape(recorded['remarks']).replace('\n', '<br/>'))
        from defense.redemo.services import current_panel_feedback
        feedback = current_panel_feedback(minutes.re_demo)
        if feedback:
            builder.add_section_header('COMMENTS SUBMITTED BY PANELISTS')
            builder.add_metadata_grid([
                (escape(row['name']), escape(row['comment']).replace('\n', '<br/>'))
                for row in feedback
            ], split_in_row=True)
    elif official or deliberation_policy(minutes.schedule):
        documented = documenter_policy(minutes.schedule)
        builder.add_section_header(('PANEL DECISION' if not source_for(minutes.schedule)
            else 'RECORDED PANEL DECISION') if documented else 'OFFICIAL PANEL DECISION')
        if not official:
            builder.add_metadata_grid([('Outcome', 'Awaiting documenter recording' if documenter_policy(minutes.schedule) else 'Awaiting chair confirmation')])
        else:
            labels = {'approved': 'Approved', 'approved_with_revisions': 'Approved with revisions',
                      'for_redefense': 'For re-defense', 'none': 'No revision', 'minor': 'Minor revision', 'major': 'Major revision'}
            decision_rows = [('Outcome', labels.get(official['verdict'], official['verdict']))]
            if official.get('selected_title'):
                decision_rows.append(('Selected concept', escape(official['selected_title'])))
            decision_rows.extend((escape(row['label']), labels[row['severity']]) for row in official['revision_entries'])
            demonstrations = official.get('demo_requirements') or []
            if demonstrations:
                decision_rows.append(('Required demonstrations', '<br/>'.join(
                    (f'{index}. ' if len(demonstrations) > 1 else '')
                    + escape(row['text']).replace('\n', '<br/>')
                    for index, row in enumerate(demonstrations, start=1)
                )))
            builder.add_metadata_grid(decision_rows, split_in_row=True)
            for row in official['revision_entries']:
                if row.get('instructions'):
                    builder.add_subsection_header(escape(row['label']))
                    builder.add_paragraph(escape(row['instructions']).replace('\n', '<br/>'))
            for label, text in [('Decision reason', official.get('reason')), ('Panel instructions', official.get('instructions'))]:
                if text:
                    builder.add_subsection_header(label)
                    builder.add_paragraph(escape(text).replace('\n', '<br/>'))

    # 3. Panelist Comments / Suggestions Table
    builder.add_section_header("PANELIST COMMENTS & SUGGESTIONS")

    headers = [
        "PANELIST",
        "COMMENTS / SUGGESTIONS",
    ]

    rows = []
    for c in comments:
        role_tag = f" ({escape(c.panelist_role_snapshot)})" if c.panelist_role_snapshot else ""
        panelist_label = f"<b>{escape(c.panelist_name_snapshot or 'Panelist')}</b>{role_tag}"
        comments_html = escape(c.comments).replace('\n', '<br/>') if c.comments else "<i>Not recorded yet.</i>"
        rows.append([panelist_label, comments_html])

    if not rows:
        rows.append([
            "Panelists",
            "<i>Panelist comments have not been recorded.</i>",
        ])

    # One logical row per panelist. Top alignment keeps the name at the start
    # when a page-sized comment must split, without ReportLab carrying large
    # middle-alignment padding into otherwise empty continuation pages.
    comments_style = defensys_table_style()
    comments_style.add('VALIGN', (0, 1), (-1, -1), 'TOP')
    builder.add_table(
        headers=headers,
        rows=rows,
        col_widths=[1.8 * inch, builder.usable_width - 1.8 * inch],
        bold_cols=[0],
        repeat_headers=True,
        split_in_row=True,
        custom_style=comments_style,
    )

    # 4. Certification & Signatures Section
    if signatories is None:
        signatories = []
        for label, role, name, user, signed_at in [
            ('Prepared by:', 'Documenter', minutes.documenter_name, minutes.documenter_signed_by, minutes.documenter_signed_at),
            ('Noted by:', 'Capstone Adviser', minutes.adviser_name, minutes.adviser_signed_by, minutes.adviser_signed_at),
            ('Approved by:', 'IT Program Chairperson', 'IT Program Chairperson', minutes.chairman_signed_by, minutes.chairman_signed_at),
        ]:
            signer = {'label': label, 'role': role, 'name': user.get_full_name() or user.username if user else name}
            if signed_at and user and user.e_signature:
                with user.e_signature.open('rb') as signature:
                    signer['signature_image'] = signature.read()
                signer['signed_at'] = signed_at.strftime('%B %d, %Y')
            signatories.append(signer)
    builder.add_signatures(
        prepared_by=minutes.documenter_name or "Documenter",
        prepared_role="Documenter / Evaluator",
        noted_by=minutes.adviser_name or "Capstone Adviser",
        noted_role="Capstone Adviser / Panel Chair",
        approved_by="IT Program Chairperson",
        approved_role="IT Program Chairperson",
        signatories=signatories,
        include_signatures=include_signatures,
    )

    return builder.build()
