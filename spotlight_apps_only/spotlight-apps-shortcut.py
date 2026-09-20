#!/usr/bin/env python3
"""Make Command-Space open macOS's native Apps view, with reversible hotkeys.

No source-suppression list, event tap, daemon, or index changes. No arguments
prints help; only `apply` and `restore` modify preferences. See README.md.
"""

import argparse
import copy
import ctypes
import datetime
import fcntl
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import uuid


DOMAIN = "com.apple.symbolichotkeys"
KEY = "AppleSymbolicHotKeys"
TARGETS = ("64", "160")  # General Spotlight; native Apps / former Launchpad.
COMMAND_SPACE = [32, 49, 1048576]  # Space character, hardware key, Command flag.
APPS = Path("/System/Applications/Apps.app")
ACTIVATE = "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"
BACKUP_NAME = "shortcut-backup.plist"
MAX_BYTES = 1024 * 1024


class ShortcutError(Exception):
    pass


def checked_map(value):
    if value is None:
        return {}
    if not isinstance(value, dict) or any(
        not isinstance(k, str) or not k.isdigit() or not isinstance(v, dict)
        for k, v in value.items()
    ):
        raise ShortcutError("Unexpected shortcut preference format; nothing will be guessed.")
    return copy.deepcopy(value)


def entry_state(mapping, key):
    return {"present": key in mapping, "value": copy.deepcopy(mapping.get(key, {}))}


def states(mapping):
    return {key: entry_state(mapping, key) for key in TARGETS}


def apply_plan(value):
    mapping = checked_map(value)
    for key, entry in mapping.items():
        parameters = entry.get("value", {}).get("parameters", [])
        if key not in TARGETS and entry.get("enabled") and len(parameters) == 3:
            if parameters[1:] == COMMAND_SPACE[1:]:
                raise ShortcutError("Command-Space conflicts with system shortcut " + key)
    # Keep any existing Spotlight parameters; only disable its enabled flag.
    mapping.setdefault("64", {})["enabled"] = False
    mapping["160"] = {"enabled": True, "value": {
        "parameters": list(COMMAND_SPACE), "type": "standard"}}
    return mapping


def make_backup(before, after, runtime):
    return {"schema": 1, "domain": DOMAIN, "key": KEY, "uid": os.getuid(),
            "created": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "keyWasPresent": before is not None,
            "original": states(checked_map(before)), "applied": states(after),
            "originalRuntime": runtime}


def validate_backup(backup):
    if not isinstance(backup, dict) or backup.get("schema") != 1 or \
            backup.get("domain") != DOMAIN or backup.get("key") != KEY or \
            backup.get("uid") != os.getuid() or \
            type(backup.get("keyWasPresent")) is not bool:
        raise ShortcutError("Backup identity/format does not match this user and tool.")
    for name in ("original", "applied"):
        group = backup.get(name)
        if not isinstance(group, dict) or set(group) != set(TARGETS):
            raise ShortcutError("Backup has unexpected shortcut entries.")
        for entry in group.values():
            if not isinstance(entry, dict) or set(entry) != {"present", "value"} or \
                    type(entry["present"]) is not bool or not isinstance(entry["value"], dict):
                raise ShortcutError("Backup has malformed shortcut entries.")
    expected = apply_plan({k: v["value"] for k, v in backup["original"].items() if v["present"]})
    if backup["applied"] != states(expected):
        raise ShortcutError("Backup does not describe this tool's Command-Space mapping.")
    runtime = backup.get("originalRuntime")
    if not isinstance(runtime, dict) or set(runtime) != set(TARGETS):
        raise ShortcutError("Backup is missing the original active shortcut bindings.")
    for entry in runtime.values():
        if not isinstance(entry, dict) or type(entry.get("enabled")) is not bool or \
                not isinstance(entry.get("parameters"), list) or len(entry["parameters"]) != 3 or \
                any(type(n) is not int for n in entry["parameters"]):
            raise ShortcutError("Backup has invalid active shortcut bindings.")
    return backup


def restore_plan(current, backup):
    validate_backup(backup)
    result = checked_map(current)
    # Do not overwrite a user's later edits to the two shortcuts we own.
    for key in TARGETS:
        if entry_state(result, key) not in (backup["original"][key], backup["applied"][key]):
            raise ShortcutError("Shortcut " + key + " changed since apply; refusing to overwrite it.")
    for key in TARGETS:
        entry = backup["original"][key]
        if entry["present"]:
            result[key] = copy.deepcopy(entry["value"])
        else:
            result.pop(key, None)
    return result if result or backup["keyWasPresent"] else None


class Preferences:
    """Read/write ONE CFPreferences key; never import an entire preference domain."""

    def __init__(self):
        self.cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        ptr = ctypes.c_void_p
        signatures = {
            "CFStringCreateWithCString": (ptr, [ptr, ctypes.c_char_p, ctypes.c_uint32]),
            "CFPreferencesCopyValue": (ptr, [ptr, ptr, ptr, ptr]),
            "CFPreferencesSetValue": (None, [ptr, ptr, ptr, ptr, ptr]),
            "CFPreferencesSynchronize": (ctypes.c_bool, [ptr, ptr, ptr]),
            "CFPreferencesAppValueIsForced": (ctypes.c_bool, [ptr, ptr]),
            "CFPropertyListCreateData": (ptr, [ptr, ptr, ctypes.c_long, ctypes.c_ulong, ptr]),
            "CFPropertyListCreateWithData": (ptr, [ptr, ptr, ctypes.c_ulong, ptr, ptr]),
            "CFDataCreate": (ptr, [ptr, ptr, ctypes.c_long]),
            "CFDataGetLength": (ctypes.c_long, [ptr]),
            "CFDataGetBytePtr": (ptr, [ptr]), "CFRelease": (None, [ptr]),
        }
        for name, (result, arguments) in signatures.items():
            fn = getattr(self.cf, name)
            fn.restype, fn.argtypes = result, arguments
        self.user = ptr.in_dll(self.cf, "kCFPreferencesCurrentUser")
        self.host = ptr.in_dll(self.cf, "kCFPreferencesAnyHost")
        self.domain = self.cf.CFStringCreateWithCString(None, DOMAIN.encode(), 0x08000100)
        self.key = self.cf.CFStringCreateWithCString(None, KEY.encode(), 0x08000100)
        if not self.domain or not self.key:
            raise ShortcutError("Could not allocate preference identifiers.")

    def close(self):
        self.cf.CFRelease(self.key)
        self.cf.CFRelease(self.domain)

    def sync(self):
        if not self.cf.CFPreferencesSynchronize(self.domain, self.user, self.host):
            raise ShortcutError("macOS could not synchronize shortcut preferences.")

    def read(self):
        self.sync()
        value = self.cf.CFPreferencesCopyValue(self.key, self.domain, self.user, self.host)
        if not value:
            return None
        data = None
        try:
            data = self.cf.CFPropertyListCreateData(None, value, 200, 0, None)
            if not data:
                raise ShortcutError("Could not serialize existing shortcuts.")
            size = self.cf.CFDataGetLength(data)
            if not 0 < size <= MAX_BYTES:
                raise ShortcutError("Unexpected shortcut preference size.")
            result = plistlib.loads(ctypes.string_at(self.cf.CFDataGetBytePtr(data), size))
            return checked_map(result)
        finally:
            if data:
                self.cf.CFRelease(data)
            self.cf.CFRelease(value)

    def write(self, value):
        if self.cf.CFPreferencesAppValueIsForced(self.key, self.domain):
            raise ShortcutError("Shortcut preferences are managed; refusing to override them.")
        data, native = None, None
        try:
            if value is not None:
                payload = plistlib.dumps(checked_map(value), fmt=plistlib.FMT_BINARY)
                buffer = ctypes.create_string_buffer(payload)
                data = self.cf.CFDataCreate(None, buffer, len(payload))
                if not data:
                    raise ShortcutError("Could not allocate new preferences.")
                native = self.cf.CFPropertyListCreateWithData(None, data, 0, None, None)
                if not native:
                    raise ShortcutError("Could not decode new preferences.")
            self.cf.CFPreferencesSetValue(self.key, native, self.domain, self.user, self.host)
            self.sync()
        finally:
            if native:
                self.cf.CFRelease(native)
            if data:
                self.cf.CFRelease(data)


class ActiveBindings:
    """Read-only WindowServer checks. No synthetic keys or Accessibility access."""

    def __init__(self):
        lib = ctypes.CDLL("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight")
        self.get = lib.CGSGetSymbolicHotKeyValue
        self.get.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint16),
                            ctypes.POINTER(ctypes.c_uint16), ctypes.POINTER(ctypes.c_uint64)]
        self.get.restype = ctypes.c_int
        self.enabled = lib.CGSIsSymbolicHotKeyEnabled
        self.enabled.argtypes, self.enabled.restype = [ctypes.c_int], ctypes.c_bool

    def read(self, key, optional=False):
        char, code, flags = ctypes.c_uint16(), ctypes.c_uint16(), ctypes.c_uint64()
        error = self.get(int(key), ctypes.byref(char), ctypes.byref(code), ctypes.byref(flags))
        if error:
            if optional:
                return None
            raise ShortcutError("Cannot read active system shortcut " + key + " (code " + str(error) + ").")
        return {"enabled": bool(self.enabled(int(key))), "parameters": [char.value, code.value, flags.value]}

    def targets(self):
        return {key: self.read(key) for key in TARGETS}

    def check_conflicts(self):
        # Includes defaults that are absent from the user's preference overrides.
        for key in range(1024):
            if str(key) in TARGETS:
                continue
            binding = self.read(str(key), optional=True)
            if binding and binding["enabled"] and binding["parameters"][1:] == COMMAND_SPACE[1:]:
                raise ShortcutError("Command-Space is already used by system shortcut " + str(key))


def active_matches_apply(runtime):
    return not runtime["64"]["enabled"] and runtime["160"]["enabled"] and \
        runtime["160"]["parameters"] == COMMAND_SPACE


def original_active_matches(runtime, original):
    # Disabled entries may retain cached key codes until the next login.
    return all(runtime[k]["enabled"] == original[k]["enabled"] and
               (not original[k]["enabled"] or runtime[k]["parameters"] == original[k]["parameters"])
               for k in TARGETS)


def activate():
    try:
        subprocess.run([ACTIVATE, "-u"], check=True, capture_output=True, timeout=15)
    except (OSError, subprocess.SubprocessError) as exc:
        raise ShortcutError("Preferences were saved, but shortcut activation failed. "
                            "Log out/in or run restore; do not assume Command-Space changed.") from exc


def preflight():
    if sys.platform != "darwin":
        raise ShortcutError("This tool is for macOS only.")
    if os.geteuid() == 0 or os.geteuid() != os.getuid():
        raise ShortcutError("Run as your normal logged-in user, not sudo/root.")
    version = subprocess.check_output(["/usr/bin/sw_vers", "-productVersion"], text=True).strip()
    if int(version.split(".")[0]) not in (26, 27):
        raise ShortcutError("Only macOS 26/27 are recognized; review compatibility before using another version.")
    with (APPS / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if info.get("CFBundleIdentifier") != "com.apple.apps.launcher" or not os.access(ACTIVATE, os.X_OK):
        raise ShortcutError("Native Apps launcher / shortcut activation tool unavailable.")
    return version


def private_directory(path):
    # Reject symlinks throughout the state path, not just the final component.
    for component in (path, *path.parents):
        if component.is_symlink():
            raise ShortcutError("Backup path contains a symlink: " + str(component))
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    if path.is_symlink():
        raise ShortcutError("Backup directory became a symlink.")
    info = path.stat()
    if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
        raise ShortcutError("Backup directory must be owned by you with mode 0700: " + str(path))


def open_private(path, flags):
    fd = os.open(str(path), flags | os.O_NOFOLLOW, 0o600)
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or \
            stat.S_IMODE(info.st_mode) & 0o077 or info.st_nlink != 1:
        os.close(fd)
        raise ShortcutError("Expected a private, owned, single-link regular file: " + str(path))
    return fd


def read_backup(path):
    with os.fdopen(open_private(path, os.O_RDONLY), "rb") as stream:
        data = stream.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise ShortcutError("Backup is unexpectedly large.")
    return validate_backup(plistlib.loads(data))


def save_backup(path, backup):
    # Exclusive creation, durable data, then durable directory entry; never replace.
    with os.fdopen(open_private(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL), "wb") as stream:
        stream.write(plistlib.dumps(backup, fmt=plistlib.FMT_XML))
        stream.flush()
        os.fsync(stream.fileno())
    directory_fd = os.open(str(path.parent), os.O_RDONLY)
    try:
        os.fsync(directory_fd)
    finally:
        os.close(directory_fd)
    if read_backup(path) != backup:
        raise ShortcutError("Backup verification failed; preferences were not written.")


def apply(store, active, backup_path, activate_fn=activate):
    before = store.read()
    desired = apply_plan(before)
    active.check_conflicts()
    if backup_path.exists() or backup_path.is_symlink():
        backup = read_backup(backup_path)
        # A prior apply/failure can be retried, but never adopt a stale original.
        restore_plan(before, backup)
        if states(desired) != backup["applied"]:
            raise ShortcutError("Existing backup belongs to different original bindings; restore first.")
    else:
        if states(checked_map(before)) == states(desired):
            raise ShortcutError("Apps-only bindings already exist without this tool's backup; refusing to invent an original state.")
        backup = make_backup(before, desired, active.targets())
        save_backup(backup_path, backup)
    if store.read() != before:
        raise ShortcutError("Shortcuts changed during preparation. Nothing was written; inspect before retrying.")
    if before != desired:
        store.write(desired)
    if store.read() != desired:
        raise ShortcutError("Saved shortcut readback differs; retain the backup and inspect/restore.")
    activate_fn()
    if not active_matches_apply(active.targets()):
        raise ShortcutError("Preferences saved, but active bindings did not match. Log out/in and check status, or restore.")
    print("Verified: Command-Space now invokes the native Apps view instead of general Spotlight search.")
    print("Type an app name there. Other Spotlight entry points/modes are unchanged.")
    print("Backup: " + str(backup_path))


def restore(store, active, backup_path, activate_fn=activate):
    backup = read_backup(backup_path)
    before = store.read()
    desired = restore_plan(before, backup)
    if store.read() != before:
        raise ShortcutError("Shortcuts changed during preparation; restore was not written.")
    if before != desired:
        store.write(desired)
    if store.read() != desired:
        raise ShortcutError("Restore readback did not match; backup retained.")
    activate_fn()
    if not original_active_matches(active.targets(), backup["originalRuntime"]):
        raise ShortcutError("Original preferences restored, but active bindings differ. Log out/in, then rerun restore to verify.")
    archive = backup_path.with_name("shortcut-backup-restored-" + uuid.uuid4().hex + ".plist")
    # Hard-link first so archival cannot overwrite another file; retain original
    # if creating the archive fails. Both paths remain within the locked directory.
    os.link(str(backup_path), str(archive), follow_symlinks=False)
    backup_path.unlink()
    print("Verified: original shortcut entries restored; unrelated shortcuts preserved.")
    print("Backup retained: " + str(archive))


def status(store, active, backup_path):
    current = store.read()
    runtime = active.targets()
    configured = states(checked_map(current)) == states(apply_plan(current))
    print("Stored apps-only shortcut: " + ("configured" if configured else "not configured"))
    print("Active apps-only shortcut: " + ("verified" if active_matches_apply(runtime) else "not active"))
    print("General Spotlight shortcut enabled: " + str(runtime["64"]["enabled"]))
    print("Apps shortcut parameters: " + str(runtime["160"]["parameters"]))
    print("Restore backup: " + (str(backup_path) if backup_path.exists() else "none"))
    print("This checks shortcut bindings, not every result rendered by Spotlight.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", nargs="?", choices=("plan", "status", "apply", "restore", "open"))
    args = parser.parse_args(argv)
    if args.command is None:
        parser.print_help()
        return 0
    store, lock = None, None
    state = Path.home() / "Library/Application Support/macOS Utilities/Spotlight Apps Only"
    backup_path = state / BACKUP_NAME
    try:
        version = preflight()
        if args.command == "open":
            subprocess.run(["/usr/bin/open", str(APPS)], check=True, timeout=15)
            print("Requested native Apps view. No shortcut or Spotlight settings changed.")
            return 0
        store, active = Preferences(), ActiveBindings()
        if args.command == "status":
            status(store, active, backup_path)
        elif args.command == "plan":
            apply_plan(store.read())
            active.check_conflicts()
            print("macOS " + version + ": native Apps launcher and shortcut APIs available.")
            print("Would disable general Spotlight shortcut 64 and assign Command-Space to Apps shortcut 160.")
            print("Would preserve other shortcuts, Spotlight categories, indexes, and existing suppression rules.")
            print("Backup before writing: " + str(backup_path))
            print("No preferences changed. Run with apply to enable; restore undoes only these two entries.")
        else:
            private_directory(state)
            lock = open_private(state / "shortcut.lock", os.O_RDWR | os.O_CREAT)
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as exc:
                raise ShortcutError("Another shortcut operation is running.") from exc
            if args.command == "apply":
                apply(store, active, backup_path)
            else:
                restore(store, active, backup_path)
        return 0
    except (ShortcutError, OSError, ValueError, AttributeError, subprocess.SubprocessError) as exc:
        print("Error: " + str(exc), file=sys.stderr)
        if backup_path.exists():
            print("Backup retained at " + str(backup_path), file=sys.stderr)
        return 1
    finally:
        if lock is not None:
            os.close(lock)
        if store is not None:
            store.close()


if __name__ == "__main__":
    sys.exit(main())
