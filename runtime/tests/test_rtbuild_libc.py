"""rtbuild's libc-aware pruning for the Alpine/musl runtime recipe."""
from pathlib import Path
import importlib.util
import unittest


SPEC = importlib.util.spec_from_file_location("rtbuild", Path(__file__).resolve().parents[1] / "lib/rtbuild.py")
rtbuild = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(rtbuild)


class LibcPruningTest(unittest.TestCase):
    def test_musl_keeps_musl_prebuilds_and_drops_glibc_ones(self):
        self.assertIsNone(rtbuild.dsh_drop_reason(
            "node_modules/pkg/prebuilds/linux-arm64-musl/binding.node", "arm64-v8a", False, "musl"))
        self.assertEqual("foreign-prebuild", rtbuild.dsh_drop_reason(
            "node_modules/pkg/prebuilds/linux-arm64/binding.node", "arm64-v8a", False, "musl"))

    def test_glibc_keeps_glibc_prebuilds_and_drops_musl_ones(self):
        self.assertIsNone(rtbuild.dsh_drop_reason(
            "node_modules/pkg/prebuilds/linux-arm64/binding.node", "arm64-v8a", False, "glibc"))
        self.assertEqual("foreign-prebuild", rtbuild.dsh_drop_reason(
            "node_modules/pkg/prebuilds/linux-arm64-musl/binding.node", "arm64-v8a", False, "glibc"))

    def test_other_abi_is_still_rejected_on_both(self):
        for libc in ("glibc", "musl"):
            self.assertEqual("foreign-prebuild", rtbuild.dsh_drop_reason(
                "node_modules/pkg/prebuilds/linux-x64-musl/binding.node", "arm64-v8a", False, libc))


if __name__ == "__main__":
    unittest.main()
