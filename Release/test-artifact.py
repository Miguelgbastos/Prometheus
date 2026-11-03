"""Regression for the actual App Store signing rejection; no credentials/data."""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("artifact_check", Path(__file__).with_name("check-artifact.py"))
artifact = importlib.util.module_from_spec(spec)
spec.loader.exec_module(artifact)
KEY = "com.apple.developer.ubiquity-kvstore-identifier"


class CloudSigningTests(unittest.TestCase):
    def test_explicit_store_for_each_target(self):
        for bundle in artifact.BUNDLES:
            with self.subTest(bundle=bundle):
                self.assertEqual(artifact.kvstore_failures({KEY: f"{artifact.TEAM}.{bundle}"}, bundle), [])

    def test_profile_wildcard_is_not_valid_in_app_signature(self):
        for value in (f"{artifact.TEAM}.*", "$(TeamIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)",
                      "OTHERTEAM1.com.miguelbastos.prometheus", f"{artifact.TEAM}.other", "", 42):
            with self.subTest(value=value):
                self.assertTrue(artifact.kvstore_failures({KEY: value}, "com.miguelbastos.prometheus"))

    def test_absent_optional_store_does_not_require_new_capability(self):
        self.assertEqual(artifact.kvstore_failures({}, "com.miguelbastos.prometheus"), [])

    def test_mac_requires_product_category(self):
        self.assertEqual(artifact.mac_metadata_failures({"LSApplicationCategoryType": "public.app-category.productivity"}), [])
        for value in (None, "", "Productivity", "public.app-category.unknown"):
            with self.subTest(value=value):
                self.assertTrue(artifact.mac_metadata_failures({"LSApplicationCategoryType": value}))

    def test_siri_description_rejection_after_successful_upload(self):
        def metadata(description):
            return {"actions": {"Start": {"descriptionMetadata": {"descriptionText": description}}}}
        rejected = metadata({"key": "Abre o Prometheus e inicia uma gravação local neste iPhone."})
        self.assertTrue(artifact.intent_description_failures(rejected))
        self.assertTrue(artifact.intent_description_failures(metadata({"alternatives": ["Neste IPHONE"]})))
        self.assertEqual(artifact.intent_description_failures(metadata({"key": "Abre o Prometheus e inicia uma gravação local."})), [])

    def test_siri_check_does_not_reject_device_names_outside_description(self):
        value = {"actions": {"Start": {"title": {"key": "iPhone"}}}}
        self.assertEqual(artifact.intent_description_failures(value), [])
        self.assertTrue(artifact.intent_description_failures({"actions": []}))


if __name__ == "__main__":
    unittest.main()
