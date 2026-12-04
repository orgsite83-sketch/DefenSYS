"""Section-aware, evidence-backed Naive Bayes project classification.

No network calls or ORM writes. Bootstrap scores are model outputs, not
calibrated accuracy claims. Uncertain projects remain explicitly unresolved.
"""
import hashlib
import json
import logging
import pickle
import re
import warnings
from collections import OrderedDict
from copy import deepcopy
from threading import Lock
from datetime import datetime, timezone
from functools import lru_cache
from pathlib import Path

from sklearn.feature_extraction.text import TfidfVectorizer, ENGLISH_STOP_WORDS
from sklearn.naive_bayes import MultinomialNB
from sklearn import __version__ as SKLEARN_VERSION
from sklearn.exceptions import InconsistentVersionWarning

from .classification_taxonomy import (
    MODEL_VERSION, TRAINING_SOURCE, TRAINING_EXAMPLES, FOCUS_SIGNALS,
    DOMAIN_SIGNALS, TECHNOLOGY_SIGNALS,
)
from .concept_focus import concept_function_evidence
from .manuscript_sections import manuscript_sections, SECTION_VERSION

logger = logging.getLogger(__name__)
MIN_SCORE = 60.0
# Per-process bounded cache of pure predictions (a few KB each). Stored predictions
# make this a fallback; it must still exceed one multi-year analytics read.
PREDICTION_CACHE_SIZE = 4096
MIN_MARGIN = 12.0
# focus-2 (2026-12-04): general Information Systems evidence terms; stored predictions recompute.
FEATURE_VERSION = f'{SECTION_VERSION}-focus-2'
GENERIC_WORDS = {'project', 'system', 'application', 'software', 'development',
                 'implementation', 'design', 'testing', 'documentation',
                 'requirements', 'proposed', 'prototype', 'provide', 'using'}
HEADER = re.compile(
    r'^\s*(?:\d+(?:\.\d+)*[.)]?\s+)?'
    r'(abstract|introduction(?:\s*/\s*background)?|background(?: and rationale| of (?:the )?study)?|'
    r'problem statement|statement of the problem|project purpose|(?:project |specific |general )?objectives|'
    r'proposed system (?:features|and key functions)|system features|functional requirements|'
    r'main features|system functionality|scope(?: and (?:boundaries|limitations))?|methodology|'
    r'proposed development and validation plan|risk considerations and safeguards|'
    r'target beneficiaries|target users and information requirements|'
    r'expected outputs?(?: and (?:outcomes|initial success indicators))?|'
    r'preliminary technology considerations|success indicators|related (?:work|literature)|'
    r'literature review|references|bibliography|technical architecture|implementation|'
    r'technology stack|conclusion|results)\s*[:.]?\s*(.*)$', re.I,
)
METADATA = re.compile(r'^(?:team members?|adviser|advisor|section|category|course|'
                      r'concept paper page|page \d|submitted by|submitted to)\b', re.I)
TENTATIVE = re.compile(r'\b(?:may be used|could be used|might use|consider using|'
                       r'future work|not implemented|does not use)\b', re.I)


def input_hash(text):
    return hashlib.sha256((text or '').encode('utf-8')).hexdigest()


def matches(text, term, folded=None):
    """Whole-phrase match. Hot loops pass `folded` (text.casefold(), computed
    once per passage) so absent terms are rejected by a substring check
    instead of a full regex scan; the regex still decides every match."""
    if folded is not None and not _may_match(folded, term):
        return False
    return bool(_term_pattern(term).search(text))


@lru_cache(maxsize=1024)
def _term_parts(term):
    return tuple(part.casefold() for part in re.split(r'[\s\-‐-―]+', term) if part)


def _may_match(folded, term):
    # Necessary condition for _term_pattern: each word of the phrase occurs
    # case-insensitively somewhere in the text. Never a sufficient one.
    return all(part in folded for part in _term_parts(term))


@lru_cache(maxsize=512)
def _term_pattern(term):
    # PDF line wraps and editorial hyphens must not turn the same phrase into
    # different evidence. Preserve other punctuation (C++, Node.js, etc.).
    parts = re.split(r'[\s\-\u2010-\u2015]+', term)
    phrase = r'[\s\-\u2010-\u2015]+'.join(re.escape(part) for part in parts)
    return re.compile(r'(?<![\w])' + phrase + r'(?![\w])', re.I)


def section_chunks(text):
    """Preserve evidence passages while excluding metadata and citations."""
    chunks = []
    for passage in manuscript_sections(text):
        value = ' '.join(sentence for sentence in re.split(r'(?<=[.!?])\s+', passage['text'])
                         if not TENTATIVE.search(sentence))
        if value:
            chunks.append({key: passage[key] for key in ('section', 'weight', 'page')} | {'text': value})
    return chunks


def focus_feature_input(text):
    """Versioned manuscript evidence; retain trained vocabulary and thresholds."""
    chunks = section_chunks(text)
    prepared = '\n'.join(c['text'] for c in chunks for _ in range(c['weight']))
    return chunks, prepared


def _signals(chunks, taxonomy):
    found = {}
    passages = []
    for chunk in chunks:
        if passages and (passages[-1]['section'], passages[-1]['weight'], passages[-1].get('page')) == (chunk['section'], chunk['weight'], chunk.get('page')):
            passages[-1]['text'] += ' ' + chunk['text']
        else:
            passages.append(dict(chunk))
    ranked_chunks = sorted(passages, key=lambda c: -c['weight'])
    folded = [c['text'].casefold() for c in ranked_chunks]
    for label, terms in taxonomy.items():
        evidence = []
        for term in terms:
            hit = next((c for c, f in zip(ranked_chunks, folded)
                        if matches(c['text'], term, f)), None)
            if hit:
                # Return a passage around the match, rather than the start of a
                # long section that might not contain the supporting phrase.
                match = _term_pattern(term).search(hit['text'])
                start = max(0, match.start() - 120) if len(hit['text']) > 360 else 0
                excerpt = hit['text'][start:start + 360]
                evidence.append({'label': label, 'term': term,
                                 'section': hit['section'], 'page': hit.get('page'), 'excerpt': excerpt})
        if evidence:
            found[label] = evidence
    return found


def _independent_signals(evidence):
    """Singular/plural mentions and overlapping phrases supply only one cue."""
    independent = []
    family = lambda term: re.sub(r'\b(\w{4,})s\b', r'\1', term.lower())
    for hit in sorted(evidence, key=lambda h: len(h['term'])):
        if not any(matches(family(hit['term']), family(e['term'])) for e in independent):
            independent.append(hit)
    return independent


class ProjectFocusClassifier:
    def __init__(self):
        self.vectorizer = TfidfVectorizer(
            max_features=5000, stop_words=sorted(set(ENGLISH_STOP_WORDS) | GENERIC_WORDS),
            ngram_range=(1, 2), sublinear_tf=True, norm=None, min_df=1,
        )
        self.classifier = MultinomialNB(alpha=0.5)
        self.categories = list(TRAINING_EXAMPLES)
        self.is_trained = False
        self.training_source = TRAINING_SOURCE
        self.model_version = MODEL_VERSION
        # Keep predictions, not manuscript text, in bounded process memory.
        self._document_predictions = OrderedDict()
        self._document_prediction_lock = Lock()

    def classify_document(self, text, cached=None):
        if not self.is_trained:
            self.train_from_examples()
        digest = input_hash(text)
        if (isinstance(cached, dict) and cached.get('model_version') == self.model_version and
                cached.get('feature_version') == FEATURE_VERSION and
                cached.get('input_hash') == digest):
            return cached
        key = (self.model_version, FEATURE_VERSION, digest)
        with self._document_prediction_lock:
            prediction = self._document_predictions.get(key)
            if prediction is not None:
                self._document_predictions.move_to_end(key)
                return deepcopy(prediction)
        prediction = self.predict(text)
        with self._document_prediction_lock:
            self._document_predictions[key] = deepcopy(prediction)
            # 256 entries thrashed once several years of documents were read per request.
            while len(self._document_predictions) > PREDICTION_CACHE_SIZE:
                self._document_predictions.popitem(last=False)
        return prediction

    def train_from_examples(self, examples=None, *, training_source=TRAINING_SOURCE):
        examples = TRAINING_EXAMPLES if examples is None else examples
        texts, labels = [], []
        for label, passages in examples.items():
            if label not in FOCUS_SIGNALS or not passages:
                raise ValueError('Training categories must have labelled project descriptions.')
            for passage in passages:
                if not isinstance(passage, str) or not passage.strip():
                    raise ValueError('Training passages must be non-empty text.')
                texts.append(passage)
                labels.append(label)
        if len(set(labels)) < 2:
            raise ValueError('At least two labelled categories are required.')
        self.classifier.fit(self.vectorizer.fit_transform(texts), labels)
        self.categories = list(self.classifier.classes_)
        self.is_trained = True
        self.training_source = training_source
        fingerprint = hashlib.sha256(json.dumps(examples, sort_keys=True).encode('utf-8')).hexdigest()[:12]
        self.model_version = f'{MODEL_VERSION}-{fingerprint}'

    def train_from_keywords(self):
        # Compatibility for existing callers; never repeat keyword lists.
        self.train_from_examples()

    def predict(self, text, *, allow_function_fallback=True):
        if not self.is_trained:
            self.train_from_examples()
        text = text or ''
        chunks, prepared = focus_feature_input(text)
        focus = _signals(chunks, FOCUS_SIGNALS)
        domains = _signals(chunks, DOMAIN_SIGNALS)
        technologies = _signals(chunks, TECHNOLOGY_SIGNALS)
        features = self.vectorizer.transform([prepared])
        probabilities = self.classifier.predict_proba(features)[0]
        candidates = sorted(({'category': str(c), 'probability': float(p * 100),
                              'confidence': f'{p * 100:.1f}%'}
                             for c, p in zip(self.classifier.classes_, probabilities)),
                            key=lambda r: -r['probability'])
        best = candidates[0]
        score = best['probability']
        margin = score - candidates[1]['probability']
        label = best['category']
        evidence = focus.get(label, [])
        independent = _independent_signals(evidence)
        if len(re.sub(r'\s+', '', text)) < 40:
            status, reason_code = 'unresolved', 'unreadable'
            reason = 'The document has too little extracted text for project classification.'
        elif not focus or features.nnz == 0:
            status, reason_code = 'unresolved', 'insufficient_evidence'
            reason = 'Readable text is available, but it does not establish a supported computing focus.'
        elif len(independent) < 2:
            status, reason_code = 'unresolved', 'insufficient_evidence'
            reason = 'The leading category has too few independent supporting terms for an estimate.'
        elif score < MIN_SCORE:
            status, reason_code = 'unresolved', 'low_score'
            reason = 'The model score is below the acceptance threshold; candidate categories need review.'
        elif margin < MIN_MARGIN:
            status, reason_code = 'unresolved', 'ambiguous'
            reason = 'The leading computing categories are too close to choose a primary focus.'
        else:
            status, reason_code = 'estimated', 'supported'
            reason = f'Estimated {label} from {", ".join(h["term"] for h in independent[:4])} in the project description.'
        decision_method = 'naive_bayes'
        predicted = label if status == 'estimated' else 'Other'
        functional = concept_function_evidence(text, chunks)
        specialist_support = any(category not in ('Information Systems', 'Web Development', 'Mobile Development', 'Desktop Applications') and len(_independent_signals(hits)) >= 2
                                 for category, hits in focus.items())
        if (allow_function_fallback and status == 'unresolved' and reason_code in ('insufficient_evidence', 'low_score') and
                functional and not specialist_support):
            predicted, status, reason_code = 'Information Systems', 'estimated', 'supported'
            decision_method, independent = 'concept_functions', functional
            reason = ('Estimated Information Systems from proposed functions: ' +
                      '; '.join(hit['term'] for hit in functional) +
                      '. This describes the intended information workflow; platform and technologies are not inferred.')
        domain = max(domains, key=lambda d: len(domains[d])) if domains else 'Unresolved domain'
        return {
            'predicted_category': predicted, 'decision_method': decision_method,
            'candidate_category': label, 'status': status, 'reason_code': reason_code,
            # Functional rules have no calibrated probability. Preserve the raw
            # Naive Bayes candidates separately rather than inventing a score.
            'reason': reason, 'confidence_score': round(score, 2) if decision_method == 'naive_bayes' else None,
            'confidence': f'{score:.1f}%' if decision_method == 'naive_bayes' else 'Not scored (proposed functions)',
            'margin': round(margin, 2) if decision_method == 'naive_bayes' else None,
            'all_probabilities': candidates, 'top_3': candidates[:3],
            'secondary_categories': [c for c in focus if c != predicted and len(_independent_signals(focus[c])) >= 2],
            'domain': domain, 'domain_evidence': domains.get(domain, [])[:4],
            'technologies': [{'name': name, 'evidence': hits[:2]} for name, hits in technologies.items()],
            'evidence': independent[:6], 'model_version': self.model_version,
            'training_source': self.training_source, 'input_hash': input_hash(text),
            'feature_version': FEATURE_VERSION,
            'classified_at': datetime.now(timezone.utc).isoformat(),
            'acceptance': {'minimum_score': MIN_SCORE, 'minimum_margin': MIN_MARGIN,
                           'minimum_independent_terms': 2, 'minimum_independent_functions': 2,
                           'method': decision_method},
        }

    def save_model(self, filepath):
        if not self.is_trained:
            raise ValueError('Model must be trained before saving.')
        destination = Path(filepath)
        temporary = destination.with_suffix('.tmp')
        with temporary.open('wb') as output:
            pickle.dump({'vectorizer': self.vectorizer, 'classifier': self.classifier,
                         'schema_version': MODEL_VERSION, 'model_version': self.model_version,
                         'sklearn_version': SKLEARN_VERSION,
                         'training_source': self.training_source}, output)
        temporary.replace(destination)

    def load_model(self, filepath):
        path = Path(filepath)
        if path.is_file():
            # Only the application-owned model path is used by production callers.
            try:
                with warnings.catch_warnings():
                    warnings.simplefilter('error', InconsistentVersionWarning)
                    with path.open('rb') as source:
                        data = pickle.load(source)
            except InconsistentVersionWarning:
                logger.warning('Saved classifier uses a different scikit-learn version; using versioned development examples. No saved model was changed.')
                self.train_from_examples()
                return
            if (data.get('schema_version') == MODEL_VERSION and
                    data.get('sklearn_version', SKLEARN_VERSION) == SKLEARN_VERSION):
                self.vectorizer, self.classifier = data['vectorizer'], data['classifier']
                self.categories = list(self.classifier.classes_)
                self.training_source = data.get('training_source', TRAINING_SOURCE)
                self.model_version = data['model_version']
                self.is_trained = True
                return
            logger.info('Legacy or incompatible project classifier detected; using versioned development examples.')
        self.train_from_examples()


def prediction_for_text(text):
    # Lazy import avoids a cycle with the backwards-compatible public module.
    from .naive_bayes_classifier import get_classifier
    return get_classifier().predict(text)


def classification_for_document(text, cached=None):
    from .naive_bayes_classifier import get_classifier
    return get_classifier().classify_document(text, cached)
