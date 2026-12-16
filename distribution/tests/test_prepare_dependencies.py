"""Check reuse and preparation of locked native Swift dependencies."""

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from distribution.prepare_dependencies import prepare_native


class PrepareNativeDependenciesTests(unittest.TestCase):
    def test_prepares_missing_or_invalid_artifacts_and_reuses_verified_outputs(self):
        for exists, verifies in ((False, False), (True, False), (True, True)):
            with (
                self.subTest(exists=exists, verifies=verifies),
                tempfile.TemporaryDirectory() as temporary,
                patch("distribution.prepare_dependencies.MacOSSourceCheckout") as checkout,
            ):
                root = Path(temporary)
                if exists:
                    (root / "Artifacts").mkdir()
                producer = checkout.return_value
                producer.verify.return_value = verifies
                environment = {"CARGO_NET_OFFLINE": "true"}

                prepare_native(root, "window-management", "a" * 40, environment=environment)

                checkout.assert_called_once_with(root, environment=environment)
                if exists:
                    producer.verify.assert_called_once_with(check=False)
                else:
                    producer.verify.assert_not_called()
                self.assertEqual(producer.prepare.call_count, 0 if verifies else 1)
