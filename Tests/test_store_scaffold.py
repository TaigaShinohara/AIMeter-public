"""Static checks for the deliberately non-runnable App Store scaffold."""
import plistlib
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
CONFIG = ROOT / "AppStore" / "Configuration"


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


if __name__ == "__main__":
    unittest.main()
