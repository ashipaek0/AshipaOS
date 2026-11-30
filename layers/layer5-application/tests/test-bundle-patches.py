"""Fail-closed coverage for jellyfin-bundle.py's apply_appliance_patches()
and verify_wheel_matches_source()/verify_locale_index_is_inert().

No existing test calls apply_appliance_patches(): it is the code path that
rewrites installed application source from the hash-pinned patches in
patches/, and it must refuse a tampered preimage, a non-unique/missing
match, an escaping path, or a tampered replacement -- mirroring the
fail-closed proof the project's other mutation tests give every other
install-time integrity check (manifest hash, wheel-vs-source hash,
ownership/mode).

locale_index.py's exemption from the wheel-vs-source byte-exact check
(upstream regenerates its translation-completion numbers at wheel-build
time, so it cannot match the tagged git source the way every other .py
file must -- see the comment above LOCALE_INDEX_PATH) needs its own
coverage proving the exemption is narrow: it tolerates the expected kind of
drift in that one file while still catching a difference in any other
file, and still refuses a locale_index.py carrying anything beyond the
inert (locale, name, percent) data it is supposed to hold.
"""
import hashlib
import importlib.util
import io
import json
import pathlib
import tarfile
import tempfile
import unittest
import zipfile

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


VALID_LOCALE_INDEX = (
    b'"""Languages the interface can be shown in, and how complete each is."""\n'
    b'LOCALES = [("af", "Afrikaans", 19), ("ja", "\xe6\x97\xa5\xe6\x9c\xac\xe8\xaa\x9e", 99)]\n'
)


class LocaleIndexInertTests(unittest.TestCase):
    def test_the_real_shape_is_accepted(self):
        bundle.verify_locale_index_is_inert(VALID_LOCALE_INDEX)

    def test_accepted_without_a_docstring_too(self):
        bundle.verify_locale_index_is_inert(b'LOCALES = [("af", "Afrikaans", 19)]\n')

    def test_injected_code_after_the_assignment_is_rejected(self):
        with self.assertRaises(ValueError):
            bundle.verify_locale_index_is_inert(
                b'LOCALES = [("af", "Afrikaans", 19)]\nimport os\nos.system("evil")\n')

    def test_injected_code_before_the_assignment_is_rejected(self):
        with self.assertRaises(ValueError):
            bundle.verify_locale_index_is_inert(
                b'__import__("os").system("evil")\nLOCALES = [("af", "Afrikaans", 19)]\n')

    def test_non_string_locale_or_name_is_rejected(self):
        with self.assertRaises(ValueError):
            bundle.verify_locale_index_is_inert(b'LOCALES = [(1, "Afrikaans", 19)]\n')

    def test_bool_percent_is_rejected_despite_being_an_int_subclass(self):
        with self.assertRaises(ValueError):
            bundle.verify_locale_index_is_inert(b'LOCALES = [("af", "Afrikaans", True)]\n')

    def test_wrong_tuple_arity_is_rejected(self):
        with self.assertRaises(ValueError):
            bundle.verify_locale_index_is_inert(b'LOCALES = [("af", "Afrikaans", 19, "extra")]\n')

    def test_non_list_locales_is_rejected(self):
        with self.assertRaises(ValueError):
            bundle.verify_locale_index_is_inert(b'LOCALES = {"af": 19}\n')

    def test_a_second_top_level_statement_is_rejected(self):
        with self.assertRaises(ValueError):
            bundle.verify_locale_index_is_inert(
                b'LOCALES = [("af", "Afrikaans", 19)]\nANOTHER = 1\n')


class WheelMatchesSourceTests(unittest.TestCase):
    """verify_wheel_matches_source(), with source_metadata()'s own archive
    pin/pyproject checks stubbed out: this isolates the Python-file
    comparison and the locale_index.py exemption, which source_metadata()
    does not touch."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self._real_source_metadata = bundle.source_metadata
        self.addCleanup(setattr, bundle, 'source_metadata', self._real_source_metadata)
        bundle.source_metadata = lambda archive: {}

    def make_source(self, files: dict) -> pathlib.Path:
        archive = self.root / 'source.tar.gz'
        with tarfile.open(archive, 'w:gz') as tar:
            for name, data in {'mpv_shim.py': b'# real entry point\n', **files}.items():
                info = tarfile.TarInfo(f'jellyfin-mpv-shim-0000000/jellyfin_mpv_shim/{name}')
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))
        return archive

    def make_wheel(self, files: dict) -> pathlib.Path:
        wheel = self.root / 'wheel.whl'
        with zipfile.ZipFile(wheel, 'w') as archive:
            for name, data in {'mpv_shim.py': b'# real entry point\n', **files}.items():
                archive.writestr(f'jellyfin_mpv_shim/{name}', data)
        return wheel

    def test_identical_closures_match(self):
        files = {'player.py': b'x = 1\n', bundle.LOCALE_INDEX_PATH.split('/')[1]: VALID_LOCALE_INDEX}
        bundle.verify_wheel_matches_source(self.make_wheel(files), self.make_source(files))

    def test_locale_index_data_drift_alone_is_tolerated(self):
        name = bundle.LOCALE_INDEX_PATH.split('/')[1]
        source = {'player.py': b'x = 1\n', name: b'LOCALES = [("af", "Afrikaans", 19)]\n'}
        wheel = {'player.py': b'x = 1\n', name: b'LOCALES = [("af", "Afrikaans", 42)]\n'}
        bundle.verify_wheel_matches_source(self.make_wheel(wheel), self.make_source(source))

    def test_a_real_logic_file_differing_is_still_rejected(self):
        name = bundle.LOCALE_INDEX_PATH.split('/')[1]
        source = {'player.py': b'x = 1\n', name: VALID_LOCALE_INDEX}
        wheel = {'player.py': b'x = 2\n', name: VALID_LOCALE_INDEX}
        with self.assertRaisesRegex(ValueError, 'player.py'):
            bundle.verify_wheel_matches_source(self.make_wheel(wheel), self.make_source(source))

    def test_code_smuggled_into_locale_index_is_rejected_even_though_exempt_from_the_hash_check(self):
        name = bundle.LOCALE_INDEX_PATH.split('/')[1]
        source = {'player.py': b'x = 1\n', name: VALID_LOCALE_INDEX}
        wheel = {'player.py': b'x = 1\n',
                 name: b'LOCALES = [("af", "Afrikaans", 19)]\nimport os\nos.system("evil")\n'}
        with self.assertRaises(ValueError):
            bundle.verify_wheel_matches_source(self.make_wheel(wheel), self.make_source(source))

    def test_a_missing_file_is_still_rejected(self):
        name = bundle.LOCALE_INDEX_PATH.split('/')[1]
        source = {'player.py': b'x = 1\n', 'extra.py': b'y = 1\n', name: VALID_LOCALE_INDEX}
        wheel = {'player.py': b'x = 1\n', name: VALID_LOCALE_INDEX}
        with self.assertRaisesRegex(ValueError, 'extra.py'):
            bundle.verify_wheel_matches_source(self.make_wheel(wheel), self.make_source(source))


if __name__ == '__main__':
    unittest.main()
