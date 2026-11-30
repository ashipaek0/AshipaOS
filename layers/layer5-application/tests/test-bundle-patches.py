"""Fail-closed coverage for jellyfin-bundle.py's apply_appliance_patches().

No existing test calls this function: it is the code path that rewrites
installed application source from the hash-pinned patches in patches/, and
it must refuse a tampered preimage, a non-unique/missing match, an escaping
path, or a tampered replacement -- mirroring the fail-closed proof the
project's other mutation tests give every other install-time integrity
check (manifest hash, wheel-vs-source hash, ownership/mode).
"""
import hashlib
import importlib.util
import json
import pathlib
import tempfile
import unittest

LAYER = pathlib.Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('jellyfin_bundle', LAYER / 'scripts/jellyfin-bundle.py')
bundle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bundle)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


class AppliancePatchTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self.site = self.root / 'site'
        self.layer = self.root / 'layer'
        (self.layer / 'patches').mkdir(parents=True)
        self.target_rel = 'pkg/mod.py'
        target = self.site / self.target_rel
        target.parent.mkdir(parents=True)
        self.before = b'def f():\n    return OLD\n'
        self.after = b'def f():\n    return NEW\n'
        target.write_bytes(self.before)
        self.patch = {
            'path': self.target_rel,
            'before_sha256': sha256(self.before),
            'old': 'return OLD',
            'new': 'return NEW',
            'after_sha256': sha256(self.after),
        }
        self._real_layer_dir = bundle.LAYER_DIR
        self.addCleanup(setattr, bundle, 'LAYER_DIR', self._real_layer_dir)
        bundle.LAYER_DIR = self.layer

    def write_patch(self, **overrides):
        patch = {**self.patch, **overrides}
        (self.layer / 'patches' / 'tv-scale.json').write_text(json.dumps(patch))

    def test_valid_patch_applies_and_records_provenance(self):
        self.write_patch()
        bundle.apply_appliance_patches(self.site)
        self.assertEqual((self.site / self.target_rel).read_bytes(), self.after)
        records = json.loads((self.site / 'ashipaos-patches.json').read_text())
        self.assertEqual(records[0]['path'], self.target_rel)
        self.assertEqual(records[0]['after_sha256'], self.patch['after_sha256'])

    def test_tampered_target_preimage_is_rejected(self):
        (self.site / self.target_rel).write_bytes(b'def f():\n    return TAMPERED\n')
        self.write_patch()
        with self.assertRaisesRegex(ValueError, 'preimage mismatch'):
            bundle.apply_appliance_patches(self.site)

    def test_missing_old_text_is_rejected(self):
        self.write_patch(old='return MISSING')
        with self.assertRaisesRegex(ValueError, 'context mismatch'):
            bundle.apply_appliance_patches(self.site)

    def test_non_unique_old_text_is_rejected(self):
        (self.site / self.target_rel).write_bytes(self.before + self.before)
        self.write_patch(before_sha256=sha256(self.before + self.before))
        with self.assertRaisesRegex(ValueError, 'context mismatch'):
            bundle.apply_appliance_patches(self.site)

    def test_tampered_replacement_result_is_rejected(self):
        self.write_patch(new='return CORRUPTED')
        with self.assertRaisesRegex(ValueError, 'result mismatch'):
            bundle.apply_appliance_patches(self.site)
        self.assertEqual((self.site / self.target_rel).read_bytes(), self.before,
                          'target must be left untouched when the result hash fails')

    def test_path_escaping_site_packages_is_rejected(self):
        self.write_patch(path='../../../etc/passwd')
        with self.assertRaisesRegex(ValueError, 'escapes site-packages'):
            bundle.apply_appliance_patches(self.site)


if __name__ == '__main__':
    unittest.main()
