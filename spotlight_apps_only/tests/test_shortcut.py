"""Offline tests: fake preferences/activation only; never touch real shortcuts."""

import contextlib
import copy
import importlib.util
import io
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "spotlight-apps-shortcut.py"
SPEC = importlib.util.spec_from_file_location("shortcut", SCRIPT)
S = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(S)
ORIGINAL_ACTIVE = {
    "64": {"enabled": True, "parameters": [32, 49, 1048576]},
    "160": {"enabled": False, "parameters": [65535, 65535, 0]},
}
APPLIED_ACTIVE = {
    "64": {"enabled": False, "parameters": [32, 49, 1048576]},
    "160": {"enabled": True, "parameters": list(S.COMMAND_SPACE)},
}


class Store:
    def __init__(self, data=None):
        self.data = copy.deepcopy(data)
        self.writes = []

    def read(self):
        return copy.deepcopy(self.data)

    def write(self, data):
        self.writes.append(copy.deepcopy(data))
        self.data = copy.deepcopy(data)


class Active:
    def __init__(self, data=ORIGINAL_ACTIVE):
        self.data = copy.deepcopy(data)

    def targets(self):
        return copy.deepcopy(self.data)

    def check_conflicts(self):
        pass


class ShortcutTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="spotlight-shortcut-tests-")
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name)
        self.backup = self.folder / S.BACKUP_NAME
        self.quiet = contextlib.redirect_stdout(io.StringIO())
        self.quiet.__enter__()
        self.addCleanup(self.quiet.__exit__, None, None, None)

    def test_plan_preserves_every_unrelated_shortcut_and_does_not_mutate_input(self):
        original = {"64": {"enabled": True, "value": {"parameters": [1, 2, 3]}},
                    "65": {"enabled": True, "value": {"parameters": [32, 49, 1572864]}},
                    "9": {"enabled": False, "custom": b"metadata"}}
        snapshot = copy.deepcopy(original)
        desired = S.apply_plan(original)
        self.assertEqual(original, snapshot)
        self.assertEqual(desired["65"], original["65"])
        self.assertEqual(desired["9"], original["9"])
        self.assertEqual(desired["64"]["value"], original["64"]["value"])
        self.assertFalse(desired["64"]["enabled"])
        self.assertEqual(desired["160"]["value"]["parameters"], S.COMMAND_SPACE)

    def test_reject_malformed_preferences_and_conflicting_shortcut(self):
        for value in ([], "bad", {"not-an-id": {}}, {"64": True}):
            with self.assertRaises(S.ShortcutError):
                S.apply_plan(value)
        with self.assertRaisesRegex(S.ShortcutError, "conflicts"):
            S.apply_plan({"99": {"enabled": True, "value": {"parameters": S.COMMAND_SPACE}}})

    def test_missing_overrides_restore_to_missing_key(self):
        desired = S.apply_plan(None)
        backup = S.make_backup(None, desired, ORIGINAL_ACTIVE)
        self.assertIsNone(S.restore_plan(desired, backup))

    def test_original_empty_dictionary_is_not_deleted(self):
        desired = S.apply_plan({})
        backup = S.make_backup({}, desired, ORIGINAL_ACTIVE)
        self.assertEqual(S.restore_plan(desired, backup), {})

    def test_restore_retains_unrelated_changes_made_after_apply(self):
        desired = S.apply_plan(None)
        backup = S.make_backup(None, desired, ORIGINAL_ACTIVE)
        desired["99"] = {"enabled": True, "value": {"parameters": [1, 2, 3]}}
        self.assertEqual(S.restore_plan(desired, backup), {"99": desired["99"]})

    def test_restore_refuses_later_edits_to_owned_shortcuts(self):
        desired = S.apply_plan(None)
        backup = S.make_backup(None, desired, ORIGINAL_ACTIVE)
        desired["160"]["value"]["parameters"] = [1, 2, 3]
        with self.assertRaisesRegex(S.ShortcutError, "changed since apply"):
            S.restore_plan(desired, backup)

    def test_backup_identity_and_intended_mapping_are_checked(self):
        good = S.make_backup(None, S.apply_plan(None), ORIGINAL_ACTIVE)
        for key, value in (("schema", 999), ("uid", os.getuid() + 1),
                           ("domain", "other"), ("originalRuntime", {})):
            bad = copy.deepcopy(good)
            bad[key] = value
            with self.assertRaises(S.ShortcutError):
                S.validate_backup(bad)
        bad = copy.deepcopy(good)
        bad["applied"]["160"]["value"]["enabled"] = False
        with self.assertRaises(S.ShortcutError):
            S.validate_backup(bad)

    def test_backup_is_private_and_cannot_be_overwritten_or_symlinked(self):
        backup = S.make_backup(None, S.apply_plan(None), ORIGINAL_ACTIVE)
        S.save_backup(self.backup, backup)
        self.assertEqual(self.backup.stat().st_mode & 0o777, 0o600)
        self.assertEqual(S.read_backup(self.backup), backup)
        with self.assertRaises(FileExistsError):
            S.save_backup(self.backup, backup)
        alias = self.folder / "alias.plist"
        alias.symlink_to(self.backup)
        with self.assertRaises(OSError):
            S.read_backup(alias)

    def test_symlinked_state_parent_rejected_before_creating_descendants(self):
        target = self.folder / "target"
        target.mkdir()
        alias = self.folder / "alias"
        alias.symlink_to(target)
        with self.assertRaises(S.ShortcutError):
            S.private_directory(alias / "new")
        self.assertFalse((target / "new").exists())

    def test_backup_failure_prevents_preference_write(self):
        store, active = Store(), Active()
        with patch.object(S, "save_backup", side_effect=OSError("disk full")):
            with self.assertRaises(OSError):
                S.apply(store, active, self.backup, lambda: None)
        self.assertEqual(store.writes, [])

    def test_successful_apply_verifies_and_reapply_does_not_replace_backup(self):
        store, active = Store(), Active()
        def activate():
            self.assertTrue(self.backup.exists())
            active.data = copy.deepcopy(APPLIED_ACTIVE)
        S.apply(store, active, self.backup, activate)
        data = self.backup.read_bytes()
        S.apply(store, active, self.backup, activate)
        self.assertEqual(len(store.writes), 1)
        self.assertEqual(self.backup.read_bytes(), data)

    def test_concurrent_preference_change_aborts_before_write(self):
        store, active = Store(), Active()
        real_save = S.save_backup
        def change_after_backup(path, backup):
            real_save(path, backup)
            store.data = {"99": {"enabled": True}}
        with patch.object(S, "save_backup", side_effect=change_after_backup):
            with self.assertRaisesRegex(S.ShortcutError, "changed during preparation"):
                S.apply(store, active, self.backup, lambda: None)
        self.assertEqual(store.writes, [])

    def test_failed_write_or_readback_never_activates_or_claims_success(self):
        active = Active()
        with patch.object(Store, "write", side_effect=OSError("write failed")):
            with self.assertRaises(OSError):
                S.apply(Store(), active, self.backup, lambda: self.fail("must not activate"))
        self.assertTrue(self.backup.exists())
        with patch.object(Store, "write", return_value=None):
            with self.assertRaisesRegex(S.ShortcutError, "readback"):
                S.apply(Store(), active, self.backup, lambda: self.fail("must not activate"))

    def test_activation_failure_retains_recovery_backup(self):
        store, active = Store(), Active()
        with self.assertRaisesRegex(S.ShortcutError, "active bindings"):
            S.apply(store, active, self.backup, lambda: None)
        self.assertTrue(self.backup.exists())
        self.assertEqual(store.data, S.apply_plan(None))

    def test_restore_verifies_original_bindings_and_archives_backup(self):
        store, active = Store(), Active()
        S.apply(store, active, self.backup, lambda: setattr(active, "data", copy.deepcopy(APPLIED_ACTIVE)))
        store.data["99"] = {"enabled": False}
        S.restore(store, active, self.backup, lambda: setattr(active, "data", copy.deepcopy(ORIGINAL_ACTIVE)))
        self.assertEqual(store.data, {"99": {"enabled": False}})
        self.assertFalse(self.backup.exists())
        archives = list(self.folder.glob("shortcut-backup-restored-*.plist"))
        self.assertEqual(len(archives), 1)
        self.assertEqual(S.read_backup(archives[0])["originalRuntime"], ORIGINAL_ACTIVE)

    def test_failed_restore_activation_keeps_backup_and_can_be_retried(self):
        store, active = Store(), Active()
        S.apply(store, active, self.backup, lambda: setattr(active, "data", copy.deepcopy(APPLIED_ACTIVE)))
        with self.assertRaisesRegex(S.ShortcutError, "active bindings differ"):
            S.restore(store, active, self.backup, lambda: None)
        self.assertTrue(self.backup.exists())
        S.restore(store, active, self.backup, lambda: setattr(active, "data", copy.deepcopy(ORIGINAL_ACTIVE)))
        self.assertFalse(self.backup.exists())

    def test_already_configured_without_backup_is_not_adopted(self):
        store = Store(S.apply_plan(None))
        with self.assertRaisesRegex(S.ShortcutError, "without this tool's backup"):
            S.apply(store, Active(APPLIED_ACTIVE), self.backup, lambda: None)
        self.assertEqual(store.writes, [])
        self.assertFalse(self.backup.exists())

    def test_no_argument_only_prints_help_without_reading_preferences(self):
        with patch.object(S, "preflight", side_effect=AssertionError("must not inspect")):
            self.assertEqual(S.main([]), 0)


if __name__ == "__main__":
    unittest.main()
