#!/usr/bin/env python3
"""Install/uninstall/check the Oxide vault keychain native host.

Windows only. Writes the native-messaging manifest next to this
script (pointing at a small .bat launcher, because Firefox launches
the manifest "path" directly and a .py file is not executable) and
registers it under HKCU\\Software\\Mozilla\\NativeMessagingHosts\\
oxide_vault_keychain — the per-user key Firefox reads, no admin
rights needed. The branded Oxide fork may use its own registry root;
if so this script's REGISTRY_KEY is the one line to change (see
build/patches/sync-vault-windows.md).

Usage:  python install.py [--install|--uninstall|--check]
No network, no downloads. Refuses plainly on non-Windows.
"""
import json
import os
import sys

HOST_NAME = "oxide_vault_keychain"
EXTENSION_ID = "vault@oxide.orin"
REGISTRY_KEY = r"Software\Mozilla\NativeMessagingHosts" + "\\" + HOST_NAME
HERE = os.path.dirname(os.path.abspath(__file__))


def manifest_path():
    return os.path.join(HERE, HOST_NAME + ".json")


def launcher_path():
    return os.path.join(HERE, HOST_NAME + ".bat")


def build_manifest():
    return {
        "name": HOST_NAME,
        "description": "Oxide vault Windows keychain helper (DPAPI)",
        "path": launcher_path(),
        "type": "stdio",
        "allowed_extensions": [EXTENSION_ID],
    }


def write_files():
    with open(manifest_path(), "w", encoding="utf-8") as fh:
        json.dump(build_manifest(), fh, indent=2)
    # %~dp0 keeps it working wherever the install folder lives.
    with open(launcher_path(), "w", encoding="utf-8", newline="\r\n") as fh:
        fh.write("@echo off\r\n"
                 '"%~dp0python\\python.exe" "%~dp0oxide_vault_keychain.py" '
                 "%*\r\n"
                 "if errorlevel 9009 python \"%~dp0oxide_vault_keychain.py\" "
                 "%*\r\n")


def install():
    if not sys.platform.startswith("win"):
        print("Unlock with Windows is only available on Windows; "
              "nothing was installed.")
        return 1
    import winreg
    write_files()
    with winreg.CreateKey(winreg.HKEY_CURRENT_USER, REGISTRY_KEY) as key:
        winreg.SetValueEx(key, "", 0, winreg.REG_SZ, manifest_path())
    print("Installed. Restart Oxide, then turn on "
          "Settings -> Passwords & autofill -> Unlock with Windows.")
    return 0


def uninstall():
    if not sys.platform.startswith("win"):
        print("Nothing to uninstall on this system.")
        return 1
    import winreg
    try:
        winreg.DeleteKey(winreg.HKEY_CURRENT_USER, REGISTRY_KEY)
    except FileNotFoundError:
        pass
    for path in (manifest_path(), launcher_path()):
        try:
            os.remove(path)
        except FileNotFoundError:
            pass
    print("Removed. Your master password still unlocks the vault; "
          "also turn Unlock with Windows off in Oxide to delete the "
          "stored wrapped key.")
    return 0


def check():
    if not sys.platform.startswith("win"):
        print("Not Windows: helper unavailable here (expected on "
              "Linux/macOS dev machines).")
        return 1
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, REGISTRY_KEY) as key:
            value, _ = winreg.QueryValueEx(key, "")
    except FileNotFoundError:
        print("Not installed (no registry entry).")
        return 1
    ok = os.path.isfile(value) and os.path.isfile(launcher_path())
    print(("Installed: " if ok else "Broken install, manifest at: ") + value)
    return 0 if ok else 1


if __name__ == "__main__":
    arg = sys.argv[1] if len(sys.argv) > 1 else "--install"
    raise SystemExit({"--install": install, "--uninstall": uninstall,
                      "--check": check}.get(arg, check)())
