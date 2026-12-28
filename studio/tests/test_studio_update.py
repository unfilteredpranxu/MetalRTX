import io
import json
import unittest
from unittest.mock import Mock

from studio.studio_update import ASSET_ROOT, EXE_NAME, RELEASE_API, Update, check_for_update


class StudioUpdateTests(unittest.TestCase):
    def test_update_check_compares_sha_and_handles_offline(self):
        digest = "a" * 64
        release = {"assets": [
            {"name": "version.json", "browser_download_url": ASSET_ROOT + "version.json"},
            {"name": EXE_NAME, "browser_download_url": ASSET_ROOT + EXE_NAME,
             "size": 4096, "digest": f"sha256:{digest}"},
        ]}
        replies = {
            RELEASE_API: release,
            ASSET_ROOT + "version.json": {"sha": "a1b2c3d", "sha256": digest},
        }

        def open_asset(request, *, timeout):
            self.assertEqual(timeout, 5)
            return io.BytesIO(json.dumps(replies[request.full_url]).encode("utf-8"))

        opener = Mock(side_effect=open_asset)
        self.assertIsNone(check_for_update("A1B2C3D", opener))
        self.assertEqual(check_for_update("deadbee", opener), Update("a1b2c3d", 4096, digest))
        replies[ASSET_ROOT + "version.json"]["sha256"] = "b" * 64
        self.assertIsNone(check_for_update("deadbee", opener))
        self.assertIsNone(check_for_update("deadbee", Mock(side_effect=TimeoutError)))
