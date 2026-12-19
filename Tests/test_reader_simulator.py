"""Test simulator targeting with a fake simctl. Never boot a real device."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class ReaderSimulatorTests(unittest.TestCase):
    beta = "11111111-1111-4111-8111-111111111111"
    main = "22222222-2222-4222-8222-222222222222"

    def select(self, pin, devices):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            script = root / "Tests/ReaderWebLab/run.sh"
            script.parent.mkdir(parents=True)
            shutil.copyfile(Path(__file__).parent / "ReaderWebLab/run.sh", script)
            if pin is not None:
                (root / ".nx-beta-simulator-udid").write_text(pin)
            stub = root / "xcrun"
            stub.write_text('#!/bin/bash\nprintf "%s\\n" "$@" >> "$HOME/calls"\necho "$DEVICES"\n')
            stub.chmod(0o700)
            env = dict(os.environ, HOME=str(root), PATH=f"{root}:{os.environ['PATH']}",
                       DEVICES=json.dumps({"devices": {"iOS": devices}}))
            result = subprocess.run(["bash", str(script), "--device-id"], env=env,
                                    capture_output=True, text=True)
            device_set = "build/reader-web-lab/Devices" if pin is None else "Library/Developer/CoreSimulator/Devices"
            self.assertEqual((root / "calls").read_text().splitlines(),
                             ["simctl", "--set", str(root / device_set), "list", "devices", "available", "--json"])
            return result

    def setUp(self):
        self.device = dict(name="NX Beta - iPhone 15 Pro", udid=self.beta,
                           deviceTypeIdentifier="com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro")

    def test_pin_wins_even_when_a_second_device_has_the_same_name(self):
        result = self.select(self.beta, [dict(self.device, udid=self.main), self.device])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), self.beta)

    def test_invalid_pin_or_device_never_falls_back(self):
        for pin, devices in [(self.beta, []), ("booted", [self.device]), ("", [self.device]),
                             (self.main, [self.device]), (self.beta, [dict(self.device, name="main")]),
                             (self.beta, [dict(self.device, deviceTypeIdentifier="other")])]:
            with self.subTest(pin=pin, devices=devices):
                result = self.select(pin, devices)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")

    def test_unconfigured_checkout_stays_in_its_private_set(self):
        self.assertEqual(self.select(None, [self.device]).stdout.strip(), self.beta)
        self.assertNotEqual(self.select(None, [self.device, self.device]).returncode, 0)
