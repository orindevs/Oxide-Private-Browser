#!/usr/bin/env python3
"""Oxide Vault Windows keychain helper (native-messaging host).

Wraps/unwraps the Oxide vault data key with Windows DPAPI
(CryptProtectData / CryptUnprotectData, current-user scope, UI
forbidden) via ctypes — Python standard library only, no PowerShell,
no network, no telemetry. A copy of the wrapped blob is also kept in
Windows Credential Manager (generic credential "OxideVault/<keyId>")
when available, and removed on "forget"; the blob Oxide stores in its
profile is the one used for unwrap, so a copied profile still cannot
be unwrapped on another machine/account.

Protocol (Firefox native messaging): 4-byte little-endian length +
UTF-8 JSON, one request -> one response, then the host exits when
stdin closes. Requests:
  {"op": "status"}
  {"op": "wrap",   "keyId": "<32 hex>", "key": "<base64 32 bytes>"}
  {"op": "unwrap", "keyId": "<32 hex>", "wrapped": "<base64 blob>"}
  {"op": "forget", "keyId": "<32 hex>"}
Responses: {"ok": true, ...} or {"ok": false, "error": "<plain text>"}.

The DPAPI optional-entropy is bound to the vault keyId, so a blob
wrapped for one vault cannot be unwrapped as another.

Windows Hello: presence verification (UserConsentVerifier WinRT, or
WebAuthn platform authenticator) is not reachable from Python stdlib.
This helper therefore reports helloAvailable=false and never fakes a
Hello prompt. The boundary is request_hello_presence() below: a
future compiled helper (or fork chrome code) implements it there and
flips the flag; until then "Unlock with Windows" means DPAPI
user-scope only, which protects against a copied profile/disk, not
against malware already running as the same Windows user.

On non-Windows systems every op except status fails plainly.
"""
import base64
import ctypes
import json
import re
import struct
import sys

MAX_FRAME = 1024 * 1024
KEY_ID_RE = re.compile(r"^[0-9a-f]{32}$")
DESCRIPTION = "Oxide vault key"
CRED_PREFIX = "OxideVault/"

IS_WINDOWS = sys.platform.startswith("win")


# ---------------------------------------------------------------- DPAPI
class _DataBlob(ctypes.Structure):
    _fields_ = [("cbData", ctypes.c_ulong),
                ("pbData", ctypes.POINTER(ctypes.c_ubyte))]


def _blob(data: bytes) -> _DataBlob:
    buf = ctypes.create_string_buffer(data, len(data)) if data else None
    return _DataBlob(len(data),
                     ctypes.cast(buf, ctypes.POINTER(ctypes.c_ubyte))
                     if buf else None), buf


def _crypt32():
    if not IS_WINDOWS:
        raise OSError("DPAPI is only available on Windows")
    return ctypes.windll.crypt32  # noqa: S106 - Windows-only attribute


def _kernel32():
    return ctypes.windll.kernel32


CRYPTPROTECT_UI_FORBIDDEN = 0x1
# Deliberately NOT CRYPTPROTECT_LOCAL_MACHINE (0x4): user scope only.


def dpapi_protect(data: bytes, entropy: bytes) -> bytes:
    crypt32 = _crypt32()
    in_blob, _keep1 = _blob(data)
    ent_blob, _keep2 = _blob(entropy)
    out_blob = _DataBlob()
    ok = crypt32.CryptProtectData(
        ctypes.byref(in_blob), DESCRIPTION, ctypes.byref(ent_blob),
        None, None, CRYPTPROTECT_UI_FORBIDDEN, ctypes.byref(out_blob))
    if not ok:
        raise OSError("Windows could not protect the vault key "
                      f"(error {_kernel32().GetLastError()}).")
    try:
        return ctypes.string_at(out_blob.pbData, out_blob.cbData)
    finally:
        _kernel32().LocalFree(out_blob.pbData)


def dpapi_unprotect(data: bytes, entropy: bytes) -> bytes:
    crypt32 = _crypt32()
    in_blob, _keep1 = _blob(data)
    ent_blob, _keep2 = _blob(entropy)
    out_blob = _DataBlob()
    ok = crypt32.CryptUnprotectData(
        ctypes.byref(in_blob), None, ctypes.byref(ent_blob),
        None, None, CRYPTPROTECT_UI_FORBIDDEN, ctypes.byref(out_blob))
    if not ok:
        raise OSError("Windows could not unlock this vault on this "
                      "account. Use your master password.")
    try:
        return ctypes.string_at(out_blob.pbData, out_blob.cbData)
    finally:
        _kernel32().LocalFree(out_blob.pbData)


# ------------------------------------------------------- Credential Mgr
class _Credential(ctypes.Structure):
    _fields_ = [("Flags", ctypes.c_ulong), ("Type", ctypes.c_ulong),
                ("TargetName", ctypes.c_wchar_p),
                ("Comment", ctypes.c_wchar_p),
                ("LastWritten", ctypes.c_ulonglong),
                ("CredentialBlobSize", ctypes.c_ulong),
                ("CredentialBlob", ctypes.POINTER(ctypes.c_ubyte)),
                ("Persist", ctypes.c_ulong),
                ("AttributeCount", ctypes.c_ulong),
                ("Attributes", ctypes.c_void_p),
                ("TargetAlias", ctypes.c_wchar_p),
                ("UserName", ctypes.c_wchar_p)]


CRED_TYPE_GENERIC = 1
CRED_PERSIST_LOCAL_MACHINE = 2  # survives logoff, this machine only


def cred_write(key_id: str, wrapped: bytes) -> bool:
    """Best-effort mirror of the wrapped blob in Credential Manager."""
    if not IS_WINDOWS:
        return False
    try:
        advapi32 = ctypes.windll.advapi32
        buf = ctypes.create_string_buffer(wrapped, len(wrapped))
        cred = _Credential()
        cred.Type = CRED_TYPE_GENERIC
        cred.TargetName = CRED_PREFIX + key_id
        cred.Comment = DESCRIPTION
        cred.CredentialBlobSize = len(wrapped)
        cred.CredentialBlob = ctypes.cast(
            buf, ctypes.POINTER(ctypes.c_ubyte))
        cred.Persist = CRED_PERSIST_LOCAL_MACHINE
        cred.UserName = "Oxide"
        return bool(advapi32.CredWriteW(ctypes.byref(cred), 0))
    except Exception:
        return False


def cred_delete(key_id: str) -> bool:
    if not IS_WINDOWS:
        return False
    try:
        advapi32 = ctypes.windll.advapi32
        return bool(advapi32.CredDeleteW(
            CRED_PREFIX + key_id, CRED_TYPE_GENERIC, 0))
    except Exception:
        return False


# --------------------------------------------------------- Windows Hello
def request_hello_presence() -> bool:
    """Stub boundary — NOT implemented, never faked.

    A future compiled helper would call WinRT
    UserConsentVerifier.RequestVerificationAsync here (or the fork's
    chrome code would run a WebAuthn platform-authenticator ceremony)
    and return True only on a real user-presence check.
    """
    raise NotImplementedError(
        "Windows Hello presence is not available in this helper yet.")


# ------------------------------------------------------------------ ops
def _entropy(key_id: str) -> bytes:
    return b"oxide-vault-v1:" + key_id.encode("ascii")


def _check_key_id(req) -> str:
    key_id = req.get("keyId")
    if not isinstance(key_id, str) or not KEY_ID_RE.match(key_id):
        raise ValueError("That vault key reference is not usable.")
    return key_id


def _b64decode(value, what: str) -> bytes:
    if not isinstance(value, str) or len(value) > 8192:
        raise ValueError(f"That {what} is not usable.")
    try:
        return base64.b64decode(value, validate=True)
    except Exception:
        raise ValueError(f"That {what} is damaged.")


class Host:
    """Ops with injectable DPAPI so protocol tests can mock Windows."""

    def __init__(self, protect=None, unprotect=None, is_windows=None,
                 cred_write_fn=None, cred_delete_fn=None):
        self.protect = protect or dpapi_protect
        self.unprotect = unprotect or dpapi_unprotect
        self.is_windows = IS_WINDOWS if is_windows is None else is_windows
        self.cred_write = cred_write_fn or cred_write
        self.cred_delete = cred_delete_fn or cred_delete

    def handle(self, req) -> dict:
        try:
            if not isinstance(req, dict):
                raise ValueError("That request is not usable.")
            op = req.get("op")
            if op == "status":
                return {"ok": True, "available": bool(self.is_windows),
                        "platform": sys.platform,
                        "dpapi": bool(self.is_windows),
                        "credentialManager": bool(self.is_windows),
                        "helloAvailable": False,
                        "reason": None if self.is_windows else
                        "Unlock with Windows is only available on Windows. "
                        "Use your master password."}
            if op not in ("wrap", "unwrap", "forget"):
                raise ValueError("That request is not usable.")
            if not self.is_windows:
                raise ValueError(
                    "Unlock with Windows is only available on Windows. "
                    "Use your master password.")
            key_id = _check_key_id(req)
            if op == "wrap":
                raw = _b64decode(req.get("key"), "vault key")
                if len(raw) != 32:
                    raise ValueError("That vault key is not usable.")
                wrapped = self.protect(raw, _entropy(key_id))
                mirrored = False
                try:
                    mirrored = bool(self.cred_write(key_id, wrapped))
                except Exception:
                    mirrored = False
                return {"ok": True,
                        "wrapped": base64.b64encode(wrapped).decode(),
                        "credentialManager": mirrored}
            if op == "unwrap":
                wrapped = _b64decode(req.get("wrapped"), "Windows key")
                raw = self.unprotect(wrapped, _entropy(key_id))
                if len(raw) != 32:
                    raise ValueError(
                        "Windows could not unlock this vault. "
                        "Use your master password.")
                return {"ok": True,
                        "key": base64.b64encode(raw).decode()}
            # forget
            try:
                deleted = bool(self.cred_delete(key_id))
            except Exception:
                deleted = False
            return {"ok": True, "forgotten": deleted}
        except (ValueError, OSError) as exc:
            return {"ok": False, "error": str(exc)}


# ------------------------------------------------------------- framing
def read_frame(stream):
    header = stream.read(4)
    if len(header) < 4:
        return None
    (length,) = struct.unpack("<I", header)
    if length > MAX_FRAME:
        raise ValueError("That request is too large.")
    body = stream.read(length)
    if len(body) < length:
        return None
    return json.loads(body.decode("utf-8"))


def write_frame(stream, obj) -> None:
    body = json.dumps(obj).encode("utf-8")
    stream.write(struct.pack("<I", len(body)) + body)
    stream.flush()


def main() -> int:
    host = Host()
    stream_in, stream_out = sys.stdin.buffer, sys.stdout.buffer
    while True:
        try:
            req = read_frame(stream_in)
        except Exception:
            write_frame(stream_out, {"ok": False, "error":
                                     "That request was damaged."})
            return 1
        if req is None:
            return 0
        write_frame(stream_out, host.handle(req))


if __name__ == "__main__":
    raise SystemExit(main())
