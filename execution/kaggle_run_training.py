"""Upload collected public training data to Kaggle, run the training notebook, fetch outputs.

Uses the Kaggle CLI installed in .tmp/kaggle-venv and the token in ~/.kaggle/
(access_token or kaggle.json, never printed). Everything uploaded is public
GitHub/arXiv text plus the category mapping; the dataset and notebook are
created PRIVATE. No student manuscripts or database data leave the machine.

Steps (each can be re-run safely):
    package   build .tmp/ml/kaggle-upload and .tmp/ml/kaggle-kernel
    upload    create the private dataset (or add a new version)
    run       push the notebook (Internet on, CPU) and wait for it to finish
    fetch     download outputs to .tmp/ml/kaggle-output
    all       the four steps in order

Directive: directives/document_extraction_and_ml_reliability_plan.md (layer 4).
Usage, from the repository root:
    python execution/kaggle_run_training.py all
"""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
ML = ROOT / '.tmp' / 'ml'
KAGGLE = ROOT / '.tmp' / 'kaggle-venv' / 'Scripts' / 'kaggle.exe'
DATASET_SLUG = 'project-category-training-data'
KERNEL_SLUG = 'project-category-model-training'
ARXIV_DATASET = 'Cornell-University/arxiv'


def kaggle(*args, check=True):
    command = [str(KAGGLE if KAGGLE.exists() else 'kaggle'), *args]
    result = subprocess.run(command, capture_output=True, text=True, encoding='utf-8', errors='replace')
    if check and result.returncode != 0:
        raise SystemExit(f'kaggle {" ".join(args[:2])} failed:\n{result.stdout}\n{result.stderr}')
    return result


def username():
    for line in kaggle('config', 'view').stdout.splitlines():
        if line.strip().lower().startswith('- username:'):
            name = line.split(':', 1)[1].strip()
            if name and name.lower() != 'none':
                return name
    raise SystemExit('Could not determine the Kaggle username. Is the token in ~/.kaggle/?')


def package(user):
    upload, kernel = ML / 'kaggle-upload', ML / 'kaggle-kernel'
    for folder in (upload, kernel):
        shutil.rmtree(folder, ignore_errors=True)
        folder.mkdir(parents=True)
    mapping = json.loads((ROOT / 'execution' / 'ml_category_mapping.json').read_text(encoding='utf-8'))
    # Merge parallel collector folders (.tmp/ml/github, github-b, ...), never the sample.
    sources = sorted(p for p in ML.glob('github*/repos.jsonl') if p.parent.name != 'github-sample')
    if not sources:
        raise SystemExit('No .tmp/ml/github*/repos.jsonl yet. Run execution/collect_github_repos.py first.')
    cap = mapping['limits']['per_category_per_source']
    # 1) Deduplicate across collectors; 2) group by label and by the topic whose search found
    #    the repo; 3) fill each label's cap round-robin across topics, so one popular topic
    #    (e.g. library systems) cannot crowd out hospital, school or POS systems.
    names, texts = set(), set()
    pools = defaultdict(lambda: defaultdict(list))
    for source in sources:
        for line in source.open(encoding='utf-8'):
            try:
                row = json.loads(line)
            except json.JSONDecodeError:
                continue  # interrupted last line
            if row['repo'] in names or row['text_sha'] in texts:
                continue
            names.add(row['repo'])
            texts.add(row['text_sha'])
            topic = row['query'].split()[0].split(':', 1)[1]
            pools[row['label']][topic].append(line if line.endswith('\n') else line + '\n')
    merged, kept, topic_share = [], Counter(), {}
    for label, by_topic in sorted(pools.items()):
        queues = [list(reversed(rows)) for _, rows in sorted(by_topic.items())]
        taken = Counter()
        while kept[label] < cap and any(queues):
            for topic, queue in zip(sorted(by_topic), queues):
                if queue and kept[label] < cap:
                    merged.append(queue.pop())
                    kept[label] += 1
                    taken[topic] += 1
        topic_share[label] = dict(taken.most_common())
    repos = upload / 'repos.jsonl'
    repos.write_text(''.join(merged), encoding='utf-8')
    (ML / 'kaggle-merge-report.json').write_text(json.dumps(
        {'kept': dict(sorted(kept.items())), 'by_topic': topic_share}, indent=2), encoding='utf-8')
    print('Merged from', [p.parent.name for p in sources], '->', dict(sorted(kept.items())))
    mapping = {key: value for key, value in mapping.items() if not key.startswith('_about')}
    (upload / 'ml_category_mapping.json').write_text(json.dumps(mapping, indent=2), encoding='utf-8')
    (upload / 'dataset-metadata.json').write_text(json.dumps({
        'title': 'Project category training data', 'id': f'{user}/{DATASET_SLUG}',
        'licenses': [{'name': 'other'}],
        'description': 'Public GitHub README texts labelled by repository topics, plus a category mapping.',
    }, indent=2), encoding='utf-8')
    shutil.copy2(ROOT / 'execution' / 'kaggle_train_category_model.ipynb', kernel / 'notebook.ipynb')
    (kernel / 'kernel-metadata.json').write_text(json.dumps({
        'id': f'{user}/{KERNEL_SLUG}', 'title': 'Project category model training',
        'code_file': 'notebook.ipynb', 'language': 'python', 'kernel_type': 'notebook',
        'is_private': True, 'enable_gpu': False, 'enable_tpu': False, 'enable_internet': True,
        'dataset_sources': [ARXIV_DATASET, f'{user}/{DATASET_SLUG}'],
        'competition_sources': [], 'kernel_sources': [],
    }, indent=2), encoding='utf-8')
    lines = sum(1 for _ in repos.open(encoding='utf-8'))
    print(f'Packaged {lines} GitHub examples ({repos.stat().st_size / 1e6:.0f} MB).')


def upload(user):
    folder = ML / 'kaggle-upload'
    exists = kaggle('datasets', 'status', f'{user}/{DATASET_SLUG}', check=False).returncode == 0
    if exists:
        kaggle('datasets', 'version', '-p', str(folder), '-m', 'Updated collection', '--dir-mode', 'zip')
    else:
        kaggle('datasets', 'create', '-p', str(folder), '--dir-mode', 'zip')  # private by default
    for _ in range(60):  # Kaggle processes new uploads before notebooks can mount them
        status = kaggle('datasets', 'status', f'{user}/{DATASET_SLUG}', check=False).stdout.strip().lower()
        print('dataset status:', status or 'unknown', flush=True)
        if 'ready' in status:
            return
        time.sleep(30)
    raise SystemExit('Dataset did not become ready within 30 minutes; re-run "upload" later.')


def run(user):
    kaggle('kernels', 'push', '-p', str(ML / 'kaggle-kernel'))
    started = time.time()
    while True:
        time.sleep(60)
        status = kaggle('kernels', 'status', f'{user}/{KERNEL_SLUG}', check=False).stdout.strip()
        print(f'[{(time.time() - started) / 60:.0f} min] {status}', flush=True)
        lowered = status.lower()
        if 'complete' in lowered:
            return
        if 'error' in lowered or 'cancel' in lowered:
            fetch(user)
            raise SystemExit('Notebook failed; its log was downloaded to .tmp/ml/kaggle-output.')
        if time.time() - started > 4 * 3600:
            raise SystemExit('Notebook still running after 4 hours; check it on kaggle.com.')


def fetch(user):
    out = ML / 'kaggle-output'
    out.mkdir(parents=True, exist_ok=True)
    kaggle('kernels', 'output', f'{user}/{KERNEL_SLUG}', '-p', str(out), '--force')
    print('Downloaded:', sorted(p.name for p in out.iterdir()))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('step', choices=['package', 'upload', 'run', 'fetch', 'all'])
    args = parser.parse_args()
    user = username()
    steps = ['package', 'upload', 'run', 'fetch'] if args.step == 'all' else [args.step]
    for step in steps:
        print(f'== {step}', flush=True)
        globals()[step](user)


if __name__ == '__main__':
    sys.exit(main())
