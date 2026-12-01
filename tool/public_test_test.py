#!/usr/bin/env python3
"""Run offline fixtures for public reporter and runner policy."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location('public_reporter', Path(__file__).with_name('dart_test.py'))
reporter = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(reporter)

class PublicPolicyTests(unittest.TestCase):
    def test_empty_report_fails(self):
        self.assertEqual(reporter.summarize([], 1, 0, 'fixture', 0, 1, set(), {}), 1)

    def test_positive_complete_report_passes(self):
        events = [
            {'type':'suite','suite':{'id':'s','path':'test/unit/sample_test.dart'}},
            {'type':'testStart','test':{'id':'t','suiteID':'s','name':'works'}},
            {'type':'testDone','testID':'t','result':'success'},
            {'type':'done','success':True},
        ]
        self.assertEqual(reporter.summarize(events,1,0,'fixture',0,1,set(),{}),0)

    def test_duplicate_names_fail_without_exact_entry(self):
        events = [
            {'type':'suite','suite':{'id':'s','path':'test/unit/sample_test.dart'}},
            {'type':'testStart','test':{'id':'a','suiteID':'s','name':'same'}},
            {'type':'testDone','testID':'a','result':'success'},
            {'type':'testStart','test':{'id':'b','suiteID':'s','name':'same'}},
            {'type':'testDone','testID':'b','result':'success'},
            {'type':'done','success':True},
        ]
        self.assertEqual(reporter.summarize(events,1,0,'vm-unit/unit-non-legacy',0,1,set(),{}),1)

    def test_duplicate_policy_requires_exact_multiplicity(self):
        events = [
            {'type':'suite','suite':{'id':'s','path':'test/unit/sample_test.dart'}},
            {'type':'testStart','test':{'id':'a','suiteID':'s','name':'parameterized'}},
            {'type':'testDone','testID':'a','result':'success'},
            {'type':'testStart','test':{'id':'b','suiteID':'s','name':'parameterized'}},
            {'type':'testDone','testID':'b','result':'success'},
            {'type':'done','success':True},
        ]
        key='test/unit/sample_test.dart|parameterized'
        self.assertEqual(reporter.summarize(events,1,0,'fixture',0,1,set(),{key:2}),0)
        self.assertEqual(reporter.summarize(events[:-3]+[events[-1]],1,0,'fixture',0,1,set(),{key:2}),1)

    def test_demo_exclusion_is_explicit(self):
        content = Path(__file__).with_name('dart_test.py').read_text()
        self.assertIn("if not include_demo", content)
        self.assertIn("--exclude-tags=demo", content)

    def test_retry_is_limited_to_vm_service_load_failure(self):
        events = [
            {'type':'suite','suite':{'id':'s','path':'test/unit/sample_test.dart'}},
            {'type':'testStart','test':{'id':'t','suiteID':'s','name':'loading test/unit/sample_test.dart','groupIDs':[]}},
            {'type':'error','testID':'t','error':'Service connection disposed'},
            {'type':'testDone','testID':'t','result':'error'},
            {'type':'done','success':False},
        ]
        self.assertEqual(reporter.retry_paths(events), ['test/unit/sample_test.dart'])
        events[2]['error'] = 'Compilation failed'
        self.assertEqual(reporter.retry_paths(events), [])

if __name__ == '__main__':
    unittest.main(verbosity=2)
