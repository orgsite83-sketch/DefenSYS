"""Collect labelled public GitHub repository texts for the project-category model.

Read-only toward GitHub: GraphQL search plus README text, using the logged-in
`gh` CLI's token (kept in memory, never printed or written). Labels come from
repository topics through execution/ml_category_mapping.json (distant
supervision); repositories whose topics conflict within one precedence tier
are dropped and counted.

Resumable: re-running continues from saved cursors and skips repositories
already written. Output (public data only) goes to .tmp/ml/github/:
    repos.jsonl   one labelled example per line
    state.json    finished queries and cursors
    report.json   kept/dropped counts per category and reason

Directive: directives/document_extraction_and_ml_reliability_plan.md (layer 4).

Usage, from the repository root:
    python execution/collect_github_repos.py --max-requests 4     # quick sample
    python execution/collect_github_repos.py                      # full run
"""
import argparse
from collections import Counter
import hashlib
import http.client
import json
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
GRAPHQL_URL = 'https://api.github.com/graphql'
USER_AGENT = 'ml-corpus-collector'  # generic on purpose
SEARCH_CAP = 1000  # GitHub search never returns more than 1000 results per query
YEAR_SLICES = ['created:<2018-01-01', 'created:2018-01-01..2019-12-31', 'created:2020-01-01..2020-12-31',
               'created:2021-01-01..2021-12-31', 'created:2022-01-01..2022-12-31',
               'created:2023-01-01..2023-12-31', 'created:2024-01-01..2024-12-31', 'created:>=2025-01-01']
README_FIELDS = {'r1': 'README.md', 'r2': 'readme.md', 'r3': 'Readme.md', 'r4': 'README', 'r5': 'README.rst'}
QUERY = '''query($q: String!, $first: Int!, $after: String) {
  rateLimit { cost remaining resetAt }
  search(query: $q, type: REPOSITORY, first: $first, after: $after) {
    repositoryCount
    pageInfo { hasNextPage endCursor }
    nodes { ... on Repository {
      nameWithOwner isFork isArchived description stargazerCount
      primaryLanguage { name }
      repositoryTopics(first: 30) { nodes { topic { name } } }
''' + ''.join(f'      {alias}: object(expression: "HEAD:{name}") {{ ... on Blob {{ text }} }}\n'
              for alias, name in README_FIELDS.items()) + '''    } }
  }
}'''

STOPWORDS = set('the a an and or of to in for is are this that with on it as be by from you your can use using'
                ' will which project system app application data users user'.split())


# ---------------------------------------------------------------- text cleaning

def clean_readme(text):
    """Markdown/RST/HTML to plain prose: drop code, images, badges, URLs, tables."""
    text = re.sub(r'```.*?```|~~~.*?~~~', ' ', text, flags=re.S)
    text = re.sub(r'<!--.*?-->', ' ', text, flags=re.S)
    text = re.sub(r'!\[[^\]]*\]\([^)]*\)', ' ', text)               # images / badges
    text = re.sub(r'\[!\[[^\]]*\]\([^)]*\)\]\([^)]*\)', ' ', text)   # linked badges
    text = re.sub(r'\[([^\]]*)\]\([^)]*\)', r'\1', text)             # links -> text
    text = re.sub(r'<[^>]+>', ' ', text)
    text = re.sub(r'https?://\S+|www\.\S+', ' ', text)
    text = re.sub(r'(?m)^\s*\.\. .*$', ' ', text)                    # rst directives
    text = re.sub(r'(?m)^\s*\|.*\|\s*$', ' ', text)                  # table rows
    text = re.sub(r'(?m)^ {4,}\S.*$', ' ', text)                     # indented code
    text = re.sub(r'`[^`]*`', ' ', text)
    text = re.sub(r'[#*_>=~\-]{2,}|^\s*[#>*\-+]\s*', ' ', text, flags=re.M)
    return re.sub(r'\s+', ' ', text).strip()


def looks_english(text):
    words = re.findall(r'[A-Za-z]+', text.lower())
    if len(words) < 40:
        return False
    non_ascii = sum(1 for ch in text if ord(ch) > 127 and ch.isalpha())
    return non_ascii / max(1, len(text)) < 0.05 and sum(w in STOPWORDS for w in words) / len(words) > 0.12


# ---------------------------------------------------------------- labelling

def label_for(topics, name, mapping):
    """Return (category, None) or (None, drop_reason)."""
    if topics & set(mapping['github_exclude_topics']) or re.search(mapping['github_exclude_name_pattern'], name):
        return None, 'excluded_tutorial_or_list'
    hits = {category for category, names in mapping['github_topics'].items() if topics & set(names)}
    if not hits:
        return None, 'no_mapped_topic'
    for tier in mapping['precedence']:
        level = hits & set(tier)
        if len(level) == 1:
            return level.pop(), None
        if len(level) > 1:
            return None, 'conflict:' + '+'.join(sorted(level))
    return None, 'no_mapped_topic'


def topic_of(query):
    """'topic:iot fork:false ...' -> 'iot'."""
    return query.split()[0].split(':', 1)[1]


# ---------------------------------------------------------------- GitHub access

def github_token():
    try:
        result = subprocess.run(['gh', 'auth', 'token'], capture_output=True, text=True, timeout=30, check=True)
    except (OSError, subprocess.SubprocessError):
        raise SystemExit('Could not read a token from `gh auth token`. Run `gh auth login` first.')
    token = result.stdout.strip()
    if not token:
        raise SystemExit('`gh auth token` returned nothing. Run `gh auth login` first.')
    return token


class GitHub:
    def __init__(self, token, min_interval):
        self.token, self.min_interval, self.last, self.requests = token, min_interval, 0.0, 0

    def search(self, query, after, first):
        body = json.dumps({'query': QUERY, 'variables': {'q': query, 'first': first, 'after': after}}).encode()
        for attempt in range(6):
            wait = self.min_interval - (time.monotonic() - self.last)
            if wait > 0:
                time.sleep(wait)
            self.last = time.monotonic()
            request = urllib.request.Request(GRAPHQL_URL, data=body, method='POST', headers={
                'Authorization': f'bearer {self.token}', 'User-Agent': USER_AGENT,
                'Content-Type': 'application/json'})
            try:
                with urllib.request.urlopen(request, timeout=60) as response:
                    payload = json.loads(response.read().decode('utf-8'))
                    remaining = int(response.headers.get('X-RateLimit-Remaining', '1000'))
                    reset = int(response.headers.get('X-RateLimit-Reset', '0'))
            except urllib.error.HTTPError as error:
                retry_after = int(error.headers.get('Retry-After') or 0)
                if error.code in (403, 429) or error.code >= 500:
                    delay = retry_after or min(300, 15 * 2 ** attempt)
                    print(f'  GitHub HTTP {error.code}; waiting {delay}s', flush=True)
                    time.sleep(delay)
                    continue
                raise
            except (urllib.error.URLError, TimeoutError, ConnectionError, http.client.HTTPException) as error:
                # ConnectionResetError can arrive while reading the body, after headers.
                delay = min(300, 10 * 2 ** attempt)
                print(f'  network error ({type(error).__name__}); waiting {delay}s', flush=True)
                time.sleep(delay)
                continue
            self.requests += 1
            if payload.get('errors') and not payload.get('data', {}).get('search'):
                message = '; '.join(e.get('message', '') for e in payload['errors'])[:200]
                if 'timeout' in message.lower() or 'something went wrong' in message.lower():
                    return None  # caller retries with a smaller page
                raise RuntimeError('GitHub GraphQL error: ' + message)
            if remaining < 50 and reset:
                delay = max(0, reset - int(time.time())) + 5
                print(f'  rate limit nearly used; pausing {delay}s until reset', flush=True)
                time.sleep(delay)
            return payload['data']['search']
        raise RuntimeError('GitHub request kept failing; re-run later to resume.')


# ---------------------------------------------------------------- collection

def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--out', default=str(ROOT / '.tmp' / 'ml' / 'github'))
    parser.add_argument('--mapping', default=str(ROOT / 'execution' / 'ml_category_mapping.json'))
    parser.add_argument('--max-requests', type=int, default=0, help='Stop after N API requests (0 = no limit).')
    parser.add_argument('--interval', type=float, default=1.0, help='Minimum seconds between requests.')
    parser.add_argument('--categories', default='',
                        help='Comma-separated categories to query (default all). Lets several collectors run in '
                             'parallel with different --out folders; kaggle_run_training.py merges them.')
    parser.add_argument('--topics', default='',
                        help='Comma-separated topics to query (default all mapped topics of the chosen categories). '
                             'Used to top up topics a full category skipped once it hit its cap.')
    parser.add_argument('--per-topic-cap', type=int, default=0,
                        help='Stop a topic after N kept examples (0 = no limit) so one topic cannot fill a category.')
    args = parser.parse_args()

    mapping = json.loads(Path(args.mapping).read_text(encoding='utf-8'))
    only_topics = {t.strip() for t in args.topics.split(',') if t.strip()}
    wanted = [c.strip() for c in args.categories.split(',') if c.strip()]
    unknown = set(wanted) - set(mapping['github_topics'])
    if unknown:
        raise SystemExit(f'Unknown categories: {sorted(unknown)}')
    limits = mapping['limits']
    out = Path(args.out).resolve()
    if not out.is_relative_to((ROOT / '.tmp').resolve()):
        raise SystemExit('--out must be inside the workspace .tmp directory.')
    out.mkdir(parents=True, exist_ok=True)
    repos_path, state_path, report_path = out / 'repos.jsonl', out / 'state.json', out / 'report.json'
    state = json.loads(state_path.read_text(encoding='utf-8')) if state_path.exists() else {'queries': {}}
    report = json.loads(report_path.read_text(encoding='utf-8')) if report_path.exists() else {'dropped': {}}
    dropped = Counter(report.get('dropped', {}))

    kept, topic_kept, seen_names, seen_text = Counter(), Counter(), set(), set()
    topic_full = lambda topic: bool(args.per_topic_cap) and topic_kept[topic] >= args.per_topic_cap
    if repos_path.exists():
        with repos_path.open(encoding='utf-8') as existing:
            for line in existing:
                try:
                    row = json.loads(line)
                except json.JSONDecodeError:
                    continue  # last line cut short by an interrupted run; its page is fetched again
                if not isinstance(row, dict) or 'label' not in row:
                    continue
                kept[row['label']] += 1
                topic_kept[topic_of(row['query'])] += 1
                seen_names.add(row['repo'])
                seen_text.add(row['text_sha'])
    seen_names |= set(state.get('rejected', []))
    rejected = set(state.get('rejected', []))
    cap = limits['per_category_per_source']
    github = GitHub(github_token(), args.interval)

    def save():
        state['rejected'] = sorted(rejected)
        tmp = state_path.with_suffix('.tmp')
        tmp.write_text(json.dumps(state), encoding='utf-8')
        tmp.replace(state_path)
        summary = {'mapping_version': mapping['version'], 'kept': dict(sorted(kept.items())),
                   'kept_total': sum(kept.values()), 'dropped': dict(sorted(dropped.items())),
                   'requests_this_run': github.requests}
        report_path.write_text(json.dumps(summary, indent=2), encoding='utf-8')

    def run_query(query, output):
        """Page through one search query; returns repositoryCount from the first page."""
        entry = state['queries'].setdefault(query, {'cursor': None, 'done': False, 'count': None})
        first = 25
        while not entry['done']:
            if (args.max_requests and github.requests >= args.max_requests) or topic_full(topic_of(query)):
                return entry['count']
            page = github.search(query, entry['cursor'], first)
            if page is None:
                first = max(5, first // 2)
                continue
            entry['count'] = page['repositoryCount']
            for node in page['nodes']:
                if not node:
                    continue
                name = node['nameWithOwner']
                if name in seen_names:
                    continue
                seen_names.add(name)
                topics = {t['topic']['name'] for t in node['repositoryTopics']['nodes']}
                label, reason = (None, 'fork_or_archived') if node['isFork'] or node['isArchived'] else label_for(topics, name, mapping)
                if label and kept[label] >= cap:
                    label, reason = None, 'category_full'
                text = ''
                if label:
                    readme = next((node[a]['text'] for a in README_FIELDS if node.get(a) and node[a].get('text')), '')
                    text = clean_readme(f"{node.get('description') or ''}\n\n{readme}")[:limits['max_text_characters']]
                    if len(text) < limits['min_text_characters']:
                        label, reason = None, 'readme_too_short'
                    elif not looks_english(text):
                        label, reason = None, 'not_english'
                if label:
                    digest = hashlib.sha256(text.lower()[:2000].encode()).hexdigest()
                    if digest in seen_text:
                        label, reason = None, 'duplicate_text'
                    else:
                        seen_text.add(digest)
                if not label:
                    dropped[reason] += 1
                    rejected.add(name)
                    continue
                kept[label] += 1
                topic_kept[topic_of(query)] += 1
                output.write(json.dumps({'repo': name, 'label': label, 'topics': sorted(topics),
                                         'language': (node.get('primaryLanguage') or {}).get('name'),
                                         'stars': node['stargazerCount'], 'query': query,
                                         'text_sha': digest, 'text': text}, ensure_ascii=False) + '\n')
            output.flush()
            entry['cursor'] = page['pageInfo']['endCursor']
            entry['done'] = not page['pageInfo']['hasNextPage']
            save()
        return entry['count']

    started = time.monotonic()
    with repos_path.open('a', encoding='utf-8') as output:
        for category, topics in mapping['github_topics'].items():
            if wanted and category not in wanted:
                continue
            for topic in topics:
                if (only_topics and topic not in only_topics) or topic_full(topic):
                    continue
                if kept[category] >= cap:
                    break
                if args.max_requests and github.requests >= args.max_requests:
                    break
                # Small projects first: they resemble student capstones far more than
                # famous frameworks, which "best match" ranking would otherwise favour.
                for stars in ('0..10', '11..100', '>100'):
                    base = f'topic:{topic} fork:false archived:false stars:{stars}'
                    if kept[category] >= cap or (args.max_requests and github.requests >= args.max_requests):
                        break
                    count = run_query(base, output)
                    if count and count > SEARCH_CAP:  # reach beyond the 1000-result cap by creation year
                        for year in YEAR_SLICES:
                            if kept[category] >= cap or (args.max_requests and github.requests >= args.max_requests):
                                break
                            run_query(f'{base} {year}', output)
                print(f'{category:22} {topic:30} kept so far {kept[category]:5}  '
                      f'(requests {github.requests}, {time.monotonic() - started:.0f}s)', flush=True)
    save()
    print(json.dumps(json.loads(report_path.read_text(encoding='utf-8')), indent=2))


if __name__ == '__main__':
    main()
