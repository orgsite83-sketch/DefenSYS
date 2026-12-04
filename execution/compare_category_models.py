"""Compare the current category model with a candidate on exported manuscripts (local only).

No database access, no model replacement, no network. Reads an export made by
execution/audit_curriculum_classification.py (e.g. .tmp/capstone-source-review-20261113.json)
and a candidate artifact (e.g. .tmp/ml/kaggle-output/project_focus_model.pkl).

The export has no reviewed labels, so this reports COVERAGE and AGREEMENT, not
accuracy. It writes a side-by-side table for a human to judge which model
describes each project better. Manuscript excerpts stay in the .tmp report.

Directive: directives/document_extraction_and_ml_reliability_plan.md (layer 4).
Usage, from the repository root:
    backend/venv/Scripts/python.exe execution/compare_category_models.py \\
        --export .tmp/capstone-source-review-20261113.json \\
        --candidate .tmp/ml/kaggle-output/project_focus_model.pkl
"""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--export', required=True)
    parser.add_argument('--candidate', required=True)
    parser.add_argument('--output', default=str(ROOT / '.tmp' / 'ml' / 'model-comparison.md'))
    parser.add_argument('--labels', default='', help='Optional provisional/reviewed labels JSON ({"labels": [{project_id, provisional_label}]}).')
    parser.add_argument('--extra-evidence', default='',
                        help='Optional proposal JSON ({"category", "add_terms"}): simulate added evidence terms in memory '
                             'for BOTH models during this run. Nothing in the app is changed.')
    args = parser.parse_args()
    output = Path(args.output).resolve()
    if not output.is_relative_to((ROOT / '.tmp').resolve()):
        raise SystemExit('--output must be inside the workspace .tmp directory.')
    sys.path.insert(0, str(ROOT / 'backend'))
    os.environ.setdefault('DJANGO_SETTINGS_MODULE', 'defensys_backend.settings')
    import django
    django.setup()
    from repository.deliverables.classification_evaluation import project_prediction, source_documents
    from repository.deliverables.project_classification import ProjectFocusClassifier

    if args.extra_evidence:
        from repository.deliverables.classification_taxonomy import FOCUS_SIGNALS
        proposal = json.loads(Path(args.extra_evidence).read_text(encoding='utf-8'))
        terms = FOCUS_SIGNALS[proposal['category']]
        terms.extend(t for t in proposal['add_terms'] if t not in terms)  # in-memory only
    current = ProjectFocusClassifier()
    current.train_from_examples()  # what production effectively serves (authored examples)
    candidate = ProjectFocusClassifier()
    candidate.load_model(args.candidate)
    if candidate.model_version == current.model_version or 'public' not in candidate.model_version:
        raise SystemExit('Candidate artifact did not load (version mismatch?); nothing to compare.')

    rows = json.loads(Path(args.export).read_text(encoding='utf-8'))
    table, stats = [], Counter()
    for row in rows:
        documents = source_documents(row)
        result = {}
        for name, model in (('current', current), ('candidate', candidate)):
            hybrid = project_prediction(model, documents, fallback=True)
            nb_only = project_prediction(model, documents, fallback=False)
            result[name] = hybrid
            stats[f'{name}_estimated'] += hybrid['status'] == 'estimated'
            stats[f'{name}_nb_only_estimated'] += nb_only['status'] == 'estimated'
            stats[f'{name}_by_rules'] += hybrid.get('decision_method') == 'concept_functions'
        a, b = result['current'], result['candidate']
        both = a['status'] == b['status'] == 'estimated'
        stats['both_estimated'] += both
        stats['agree_when_both'] += both and a['predicted_category'] == b['predicted_category']
        table.append({'project_id': row['project_id'], 'title': ' '.join(row.get('project_title', row['project_id']).split())[:90],
                      'current': a['predicted_category'] if a['status'] == 'estimated' else f"needs review ({a['reason_code']})",
                      'candidate': b['predicted_category'] if b['status'] == 'estimated' else f"needs review ({b['reason_code']})",
                      'candidate_raw_top1': (b.get('top_3') or [{}])[0].get('category', ''),
                      'candidate_top3': ', '.join(f"{c['category']} {c['probability']:.0f}%" for c in b.get('top_3', [])),
                      'candidate_evidence': '; '.join(h['term'] for h in b.get('evidence', [])[:4])})

    n = len(rows)
    summary = {
        'projects': n, 'candidate_model': candidate.model_version, 'candidate_source': candidate.training_source,
        'current_estimated': stats['current_estimated'], 'candidate_estimated': stats['candidate_estimated'],
        'current_nb_only_estimated': stats['current_nb_only_estimated'],
        'candidate_nb_only_estimated': stats['candidate_nb_only_estimated'],
        'current_by_rules': stats['current_by_rules'], 'candidate_by_rules': stats['candidate_by_rules'],
        'both_estimated': stats['both_estimated'], 'agree_when_both': stats['agree_when_both'],
        'current_categories': dict(Counter(r['current'] for r in table).most_common()),
        'candidate_categories': dict(Counter(r['candidate'] for r in table).most_common()),
        'note': 'Unreviewed exports: coverage/agreement only, not accuracy.',
    }
    if args.labels:
        # Abstentions count as wrong (stay in the denominator), as in the study protocol.
        labelled = {item['project_id']: item['provisional_label']
                    for item in json.loads(Path(args.labels).read_text(encoding='utf-8'))['labels']}
        scored = [r for r in table if r['project_id'] in labelled]
        majority, majority_n = Counter(labelled[r['project_id']] for r in scored).most_common(1)[0]
        minority = [r for r in scored if labelled[r['project_id']] != majority]
        # Model quality without the app's evidence gates: the raw top-1 category.
        summary['candidate_raw_top1_correct'] = sum(r['candidate_raw_top1'] == labelled[r['project_id']] for r in scored)
        for name in ('current', 'candidate'):
            summary[f'{name}_correct_vs_labels'] = sum(r[name] == labelled[r['project_id']] for r in scored)
            summary[f'{name}_correct_non_{majority.replace(" ", "_")}'] = sum(r[name] == labelled[r['project_id']] for r in minority)
            summary[f'{name}_wrong_label_given'] = sum(not r[name].startswith('needs review') and r[name] != labelled[r['project_id']]
                                                       for r in scored)
        summary['labelled_projects'] = len(scored)
        summary['non_majority_projects'] = len(minority)
        summary['always_majority_baseline'] = f'{majority}: {majority_n}/{len(scored)}'
        summary['note'] = 'Scores use the supplied label file; provisional labels are a development yardstick, not an accuracy claim.'
        for r in table:
            r['expected'] = labelled.get(r['project_id'], '')
    lines = ['# Category model comparison (unreviewed manuscripts)', '', '```json', json.dumps(summary, indent=2), '```', '',
             '| # | Project | Expected | Current | Candidate | Candidate top 3 | Candidate evidence |', '|---|---|---|---|---|---|---|']
    lines += [f"| {i} | {r['title']} | {r.get('expected', '')} | {r['current']} | {r['candidate']} | {r['candidate_top3']} | {r['candidate_evidence']} |"
              for i, r in enumerate(table, 1)]
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    print(json.dumps(summary, indent=2))
    print('Side-by-side table:', output)


if __name__ == '__main__':
    main()
