"""Offline checks for the App Store workflow. Never read credentials."""
from contextlib import redirect_stdout
import hashlib
import io
from unittest import TestCase
from unittest.mock import Mock, patch

from .asc import Client, Store, screenshots
from .cli import run
from .metadata import ReleaseError, asc_locale, listing, screenshot_files


class StoreTests(TestCase):
    def setUp(self):
        self.config, identity, self.locales, self.copyright, self.review = listing()
        self.api = Mock()
        self.api.list.return_value = [{"id": "app", "attributes": {"bundleId": identity["bundleId"]}}]
        self.store = Store(self.api, identity, self.config, {})
        self.version = {"id": "draft", "type": "appStoreVersions",
                        "attributes": {"versionString": identity["version"], "platform": "IOS",
                                       "appVersionState": "PREPARE_FOR_SUBMISSION"}}

    def test_check_is_offline(self):
        with patch("Scripts.release.cli.Client") as client:
            run("check")
            client.assert_not_called()

    def test_forbidden_requests(self):
        client = Client(token=Mock(), opener=Mock())
        for method, url in [("POST", "/v1/reviewSubmissions"), ("DELETE", "/v1/apps/app"),
                            ("GET", "https://example.org/v1/apps")]:
            with self.assertRaises(ReleaseError):
                client.request(method, url)
        client.token.assert_not_called()

    def test_exact_editable_version(self):
        self.api.list.side_effect = [[], [self.version], [], [], [{"attributes": {"state": "IN_REVIEW"}}]]
        self.assertEqual(self.store.guard(), self.version)
        for _ in range(2):
            with self.assertRaises(ReleaseError):
                self.store.guard()

    def test_initial_metadata(self):
        self.store.guard = Mock(return_value=self.version)
        self.store.versions = Mock(return_value=[self.version])
        self.store.editable_info = Mock(return_value=({"type": "appInfos", "id": "info"}, True))
        self.api.get.return_value = {"id": "SPORTS"}
        self.api.list.return_value = []
        self.store.metadata(self.version, self.locales, self.copyright)
        writes = [c.args[1] for c in self.api.create.call_args_list]
        self.assertEqual([x["locale"] for x in writes], ["en-US", "en-US", "ru", "ru"])
        self.assertTrue(all("whatsNew" not in x for x in writes))
        self.assertIn("Privacy-ru.md", writes[2]["privacyPolicyUrl"])
        self.assertEqual(asc_locale("ru-RU"), "ru")

    def test_unmanaged_screenshots_are_preserved(self):
        self.store.guard = Mock()
        group = self.config["screenshotGroups"][0]
        self.api.list.side_effect = [[{"id": "set", "attributes": {"screenshotDisplayType": group["displayType"]}}],
                                     [{"attributes": {"fileName": "custom.png"}}]]
        with self.assertRaises(ReleaseError):
            screenshots(self.store, {"id": "loc"}, group, screenshot_files(group, "en-US"))
        self.api.request.assert_not_called()
        self.api.create.assert_not_called()

    def test_existing_images_are_reused_in_order(self):
        self.store.guard = Mock()
        group = self.config["screenshotGroups"][1]
        files = screenshot_files(group, "ru-RU")
        images = [{"id": str(i), "attributes": {"fileName": f.name, "assetDeliveryState": {"state": "COMPLETE"},
                   "sourceFileChecksum": hashlib.md5(f.read_bytes()).hexdigest()}} for i, f in enumerate(files)]
        self.api.list.side_effect = [[{"id": "set", "attributes": {"screenshotDisplayType": group["displayType"]}}],
                                     list(reversed(images))]
        self.api.get.side_effect = images
        with redirect_stdout(io.StringIO()):
            screenshots(self.store, {"id": "loc", "attributes": {"locale": "ru"}}, group, files)
        self.api.create.assert_not_called()
        self.api.request.assert_called_once()
        self.assertEqual([a["id"] for a in self.api.request.call_args.args[2]["data"]], [i["id"] for i in images])

    def test_new_screenshot_upload(self):
        group = self.config["screenshotGroups"][0]
        file = screenshot_files(group, "en-US")[0]
        self.store.guard = Mock()
        self.api.list.side_effect = [[], []]
        self.api.create.side_effect = [
            {"id": "set"},
            {"id": "image", "type": "appScreenshots", "attributes": {"uploadOperations": [{"method": "PUT"}]}}
        ]
        checksum = hashlib.md5(file.read_bytes()).hexdigest()
        self.api.get.return_value = {"attributes": {"sourceFileChecksum": checksum,
                                                    "assetDeliveryState": {"state": "COMPLETE"}}}
        with patch("Scripts.release.asc.upload_asset_operations") as send, redirect_stdout(io.StringIO()):
            screenshots(self.store, {"id": "loc", "attributes": {"locale": "en-US"}}, group, [file])
        send.assert_called_once_with([{"method": "PUT"}], file.read_bytes())
        self.assertEqual(self.api.update.call_args.args[1], {"uploaded": True, "sourceFileChecksum": checksum})
        self.assertEqual(self.api.request.call_args.args[2]["data"][0]["id"], "image")

    def test_read_only_status(self):
        with patch("Scripts.release.cli.Client", return_value=self.api), redirect_stdout(io.StringIO()):
            self.api.list.side_effect = [self.api.list.return_value, [], [self.version]]
            run("status", review=True)
        for method in (self.api.create, self.api.update, self.api.request):
            method.assert_not_called()

    def test_existing_review_contact_is_updated_without_submitting(self):
        self.store.guard = Mock(return_value=self.version)
        self.api.get.return_value = {"id": "review", "type": "appStoreReviewDetails", "attributes": {}}
        with patch.dict("os.environ", {"ASC_REVIEW_CONTACT_PHONE": "+12025550123"}, clear=True):
            self.store.configure_review(self.version, self.review)
        details = self.api.update.call_args.args[1]
        self.assertEqual(details["contactPhone"], "+12025550123")
        self.assertTrue(details["demoAccountRequired"])
        self.assertIn(details["demoAccountName"], details["notes"])
        self.api.create.assert_not_called()
        self.api.request.assert_not_called()

    def test_missing_contact_stops_before_writing(self):
        self.store.guard = Mock(return_value=self.version)
        self.api.get.return_value = {"attributes": {}}
        with patch.dict("os.environ", {}, clear=True), self.assertRaises(ReleaseError):
            self.store.configure_review(self.version, self.review)
        self.api.update.assert_not_called()
        self.api.create.assert_not_called()
