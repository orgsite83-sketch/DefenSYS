"""The shipped classifier artifact must load as-is (no silent fallback to authored examples)."""
from pathlib import Path

from django.test import SimpleTestCase
from sklearn import __version__ as SKLEARN_VERSION

from .naive_bayes_classifier import NaiveBayesClassifier

ARTIFACT = Path(__file__).with_name('naive_bayes_model.pkl')


class DeployedModelTests(SimpleTestCase):
    def test_artifact_loads_with_the_installed_scikit_learn(self):
        # A version mismatch makes load_model() fall back to the small authored examples,
        # which happened in production before. requirements.txt pins the training version.
        model = NaiveBayesClassifier()
        model.load_model(ARTIFACT)
        self.assertIn('-public-', model.model_version,
                      f'naive_bayes_model.pkl did not load under scikit-learn {SKLEARN_VERSION}; '
                      'retrain it with the pinned version (execution/kaggle_train_category_model.ipynb).')
        self.assertEqual(len(model.categories), 12)

    def test_clear_project_descriptions_are_classified(self):
        model = NaiveBayesClassifier()
        model.load_model(ARTIFACT)
        cases = {
            'IoT': 'The proposed system uses ESP32 microcontrollers and soil moisture sensors that send '
                   'telemetry over MQTT to monitor greenhouse irrigation for farmers.',
            'Information Systems': 'The proposed hospital pharmacy management system replaces paper-based '
                                   'records with inventory tracking, billing, prescription records and '
                                   'generated summary reports for administrators.',
        }
        for expected, text in cases.items():
            with self.subTest(expected=expected):
                self.assertEqual(model.predict(text)['top_3'][0]['category'], expected)
