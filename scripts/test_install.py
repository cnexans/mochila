import io
import json
from pathlib import Path
import unittest
from unittest.mock import patch

import install


class InstallerTests(unittest.TestCase):
    def test_targets_same_ipad(self):
        data = {"result": {"devices": [
            {"hardwareProperties": {"deviceType": "iPad", "udid": "hardware"},
             "identifier": "core", "deviceProperties": {"name": "Pad"},
             "connectionProperties": {"pairingState": "paired"}}]}}
        device, = install.ipads(data)
        with patch.object(install, "run") as run:
            install.install("lecturas", device, "ABCDEFGHIJ", Path("/tmp"))
            self.assertIn("platform=iOS,id=hardware", run.call_args_list[1][0])
            self.assertIn("core", run.call_args_list[2][0])

    def test_android_update(self):
        device, = install.androids("emulator-5554 device\nx unauthorized\ny offline\nz device model:Mi_Tablet")
        with patch.object(install, "run") as run, patch.object(install, "adb_path", return_value="adb"):
            install.install("lecturas", device, None, Path("/tmp"))
            self.assertEqual(run.call_args[0][:5], ("adb", "-s", "z", "install", "-r"))

    def test_multiple_devices(self):
        devices = list(install.androids("a device\nb device"))
        with self.assertRaises(ValueError):
            install.select(devices, None, False)
        with patch("builtins.input", side_effect=["9", "2"]):
            self.assertEqual(install.select(devices, None, True)["id"], "b")

    def test_agent_dry_run(self):
        devices = list(install.androids("a device\nb device"))
        with patch("sys.argv", ["install.py", "lecturas", "--device", "b", "--dry-run", "--json"]), \
                patch.object(install, "discover", return_value=(devices, [])), \
                patch.object(install, "install") as deploy, patch("sys.stdout", new_callable=io.StringIO) as output:
            self.assertEqual(install.main(), 0)
            self.assertEqual(json.loads(output.getvalue())["device"]["id"], "b")
            deploy.assert_not_called()


if __name__ == "__main__":
    unittest.main()
