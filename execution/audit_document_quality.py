"""Read-only quality report for stored manuscript text and repository overviews.

Runs inside a PostgreSQL READ ONLY transaction and prints aggregate counts only:
never manuscript text, titles, names or credentials. Use it before and after a
parser change or re-extraction to see whether documents read correctly.

Directive: directives/document_extraction_and_ml_reliability_plan.md (layer 5).

Usage, from the repository root:
    backend/venv/Scripts/python.exe execution/audit_document_quality.py
    backend/venv/bin/python execution/audit_document_quality.py --output .tmp/doc-quality.json
"""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--output', default='', help='Optional JSON report path inside .tmp/ (never overwritten).')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    destination = Path(args.output).resolve() if args.output else None
    if destination and not destination.is_relative_to((root / '.tmp').resolve()):
        raise SystemExit('--output must be inside the workspace .tmp directory.')
    sys.path.insert(0, str(root / 'backend'))
    os.environ.setdefault('DJANGO_SETTINGS_MODULE', 'defensys_backend.settings')
    import django
    django.setup()
    from django.db import connection, transaction
    from repository.archive.library import OVERVIEW_VERSION, clean_document_text, document_overview
    from repository.archive.models import ArchiveEntry
    from repository.deliverables.manuscript_sections import SECTION_VERSION, has_headings
    from repository.deliverables.models import DeliverableSubmissionFile
    from repository.deliverables.pdf_processor import EXTRACTION_VERSION, GLUED_THRESHOLD, glued_ratio

    if connection.vendor != 'postgresql':
        raise SystemExit('PostgreSQL READ ONLY transactions are required.')
    with transaction.atomic():
        with connection.cursor() as cursor:
            cursor.execute('SET TRANSACTION READ ONLY')
        sources = [('deliverable_file', DeliverableSubmissionFile.objects.filter(is_current=True)),
                   ('archive_entry', ArchiveEntry.objects.all())]
        texts = {}
        empty = Counter()
        for name, queryset in sources:
            for value in queryset.values_list('extracted_text', flat=True).iterator(chunk_size=32):
                if len((value or '').strip()) < 40:
                    empty[name] += 1
                    continue
                # Identical copies (archive + deliverable) are counted once.
                texts.setdefault(hashlib.sha256(value.encode('utf-8', 'surrogatepass')).digest(), value)
        transaction.set_rollback(True)

    labels, pages, glued_pages, glued_documents, structured = Counter(), 0, 0, 0, 0
    for text in texts.values():
        page_texts = clean_document_text(text).split('\f')
        glued = sum(glued_ratio(page) > GLUED_THRESHOLD for page in page_texts)
        pages += len(page_texts)
        glued_pages += glued
        glued_documents += bool(glued)
        structured += has_headings(clean_document_text(text))
        labels[document_overview(text)['overview_label'] or 'none'] += 1
    documents = len(texts)
    report = {
        'versions': {'extraction': EXTRACTION_VERSION, 'sections': SECTION_VERSION, 'overview': OVERVIEW_VERSION},
        'distinct_documents_with_text': documents,
        'records_without_readable_text': dict(empty),
        'pages': pages,
        'glued_pages': glued_pages,
        'documents_with_glued_pages': glued_documents,
        'documents_with_recognised_headings': structured,
        'overview_sections': dict(labels),
        'overview_coverage_percent': round(100 * (documents - labels['none']) / documents, 1) if documents else None,
        'note': ('Stored text keeps the extraction it was uploaded with. Glued pages fall only after '
                 'an authorised re-extraction; overview/section changes apply immediately.'),
    }
    print(json.dumps(report, indent=2))
    if destination:
        destination.parent.mkdir(parents=True, exist_ok=True)
        with destination.open('x', encoding='utf-8') as output:
            json.dump(report, output, indent=2)


if __name__ == '__main__':
    main()
