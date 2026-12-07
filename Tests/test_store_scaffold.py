"""Static checks for the deliberately non-runnable App Store scaffold."""
import importlib.util
import plistlib
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
CONFIG = ROOT / "AppStore" / "Configuration"


_spec = importlib.util.spec_from_file_location(
    "check_store_project", ROOT / "scripts/check_store_project.py")
store_project = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(store_project)


def load(name):
    with (CONFIG / name).open("rb") as stream:
        return plistlib.load(stream)


class StoreScaffoldTests(unittest.TestCase):
    def test_host_and_widget_identity_placeholders_match(self):
        app = load("App-Info.plist")
        widget = load("Widget-Info.plist")
        keys = ("AIMeterDistribution", "AIMeterAppGroupIdentifier", "AIMeterKeychainService",
                "AIMeterWidgetKind", "AIMeterURLScheme")
        for key in keys:
            self.assertEqual(app[key], widget[key], key)
        self.assertEqual(app["AIMeterDistribution"], "app-store")
        self.assertEqual(app["CFBundleURLTypes"][0]["CFBundleURLSchemes"], [app["AIMeterURLScheme"]])

    def test_sandbox_and_widget_group_do_not_use_home_exception(self):
        app, widget = load("App.entitlements"), load("Widget.entitlements")
        self.assertTrue(app["com.apple.security.app-sandbox"])
        self.assertTrue(widget["com.apple.security.app-sandbox"])
        self.assertEqual(app["com.apple.security.application-groups"],
                         widget["com.apple.security.application-groups"])
        self.assertNotIn("com.apple.security.temporary-exception.files.home-relative-path.read-only", widget)
        self.assertNotIn("com.apple.security.network.client", widget)

    def test_build_guard_is_removed_and_not_referenced(self):
        # The compile-stopping guard was lifted in PR #26; it must not return
        # silently, and the project must not reference a missing file.
        project = (ROOT / "AppStore/AIMeterStore.xcodeproj/project.pbxproj").read_text()
        self.assertFalse((CONFIG / "StoreBuildGuard.swift").exists())
        self.assertNotIn("StoreBuildGuard", project)

    def test_project_compiles_exactly_the_current_sources(self):
        self.assertEqual(store_project.problems(ROOT), [])

    def test_privacy_manifest_declares_file_timestamp_reasons(self):
        with (ROOT / "AppStore/Resources/PrivacyInfo.xcprivacy").open("rb") as stream:
            manifest = plistlib.load(stream)
        reasons = {item["NSPrivacyAccessedAPIType"]: item["NSPrivacyAccessedAPITypeReasons"]
                   for item in manifest["NSPrivacyAccessedAPITypes"]}
        self.assertEqual(sorted(reasons["NSPrivacyAccessedAPICategoryFileTimestamp"]),
                         ["3B52.1", "C617.1"])


if __name__ == "__main__":
    unittest.main()
