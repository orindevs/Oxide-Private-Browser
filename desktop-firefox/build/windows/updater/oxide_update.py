#!/usr/bin/env python3
"""Oxide Desktop update manifest tooling (Windows-first).

Channel design (see build/patches/updater.md):
  GitHub releases of orindevs/Oxide-Private-Browser tagged
  desktop-vX.Y.Z carry:
    oxide-desktop-X.Y.Z-beta-win64.exe   (beta installer;
    stable drops the -beta suffix)
    oxide-update.json               (signed manifest, pins SHA-256)
    oxide-update.json.sig           (base64 Ed25519 signature over the
                                     exact bytes of oxide-update.json)
  The browser (build/autoconfig/oxide-native.js) checks at most once a
  day, notify-only, verifies the signature with WebCrypto Ed25519
  (present in ESR 153.9 chrome, harness-proven), and never downloads
  or runs an installer without an explicit tap.

Crypto honesty: Python's stdlib has no Ed25519 (no `cryptography`, no
PyNaCl in this environment). This module therefore carries a compact
pure-Python RFC 8032 implementation using only hashlib.sha512, so
signing/verifying a release needs no third-party package. It is slow
(~0.1-1 s per operation) and that is fine for one manifest per
release. The private key is read from a file path given on the command
line or the OXIDE_UPDATE_PRIVATE_KEY_FILE env var, is never printed,
and must live outside the repo (Qasim's machine / release secret).

Usage:
  oxide_update.py keygen --out-prefix oxide-update-key
      Writes oxide-update-key.key (base64 seed, keep secret, chmod 600)
      and oxide-update-key.pub (base64 public key for the
      oxide.update.publicKey default pref in the branded build).
  oxide_update.py make-manifest --version 0.2.0 --channel stable \
      --esr 153.9.0 --asset windows-x64=path/to/oxide-desktop-0.2.0-win64.exe \
      --out oxide-update.json
  oxide_update.py sign --key oxide-update-key.key \
      --manifest oxide-update.json --out oxide-update.json.sig
  oxide_update.py verify --pubkey <base64|file> \
      --manifest oxide-update.json --sig oxide-update.json.sig \
      [--expect-version 0.2.0 --current-version 0.1.0 --channel stable]
"""
import argparse
import base64
import hashlib
import json
import os
import sys

REPO = "orindevs/Oxide-Private-Browser"

# --- Pure-Python Ed25519 (RFC 8032), hashlib only ---------------------
_Q = 2 ** 255 - 19
_L = 2 ** 252 + 27742317777372353535851937790883648493
_D = (-121665 * pow(121666, _Q - 2, _Q)) % _Q
_I = pow(2, (_Q - 1) // 4, _Q)


def _xrecover(y):
    xx = (y * y - 1) * pow(_D * y * y + 1, _Q - 2, _Q)
    x = pow(xx, (_Q + 3) // 8, _Q)
    if (x * x - xx) % _Q != 0:
        x = (x * _I) % _Q
    if x % 2 != 0:
        x = _Q - x
    return x


_BY = (4 * pow(5, _Q - 2, _Q)) % _Q
_B = (_xrecover(_BY), _BY)


def _edwards(P, Q):
    x1, y1 = P
    x2, y2 = Q
    denom = pow(1 + _D * x1 * x2 * y1 * y2, _Q - 2, _Q)
    x3 = (x1 * y2 + x2 * y1) * denom % _Q
    denom2 = pow(1 - _D * x1 * x2 * y1 * y2, _Q - 2, _Q)
    y3 = (y1 * y2 + x1 * x2) * denom2 % _Q
    return x3, y3


def _scalarmult(P, e):
    if e == 0:
        return (0, 1)
    Q = _scalarmult(P, e // 2)
    Q = _edwards(Q, Q)
    if e & 1:
        Q = _edwards(Q, P)
    return Q


def _encodeint(y):
    return y.to_bytes(32, "little")


def _encodepoint(P):
    x, y = P
    bits = [(y >> i) & 1 for i in range(255)] + [x & 1]
    return bytes(sum(bits[i * 8 + j] << j for j in range(8)) for i in range(32))


def _decodeint(s):
    return int.from_bytes(s, "little")


def _decodepoint(s):
    y = sum(((s[i // 8] >> (i % 8)) & 1) << i for i in range(255))
    if y >= _Q:
        raise ValueError("non-canonical point")
    x = _xrecover(y)
    if x & 1 != ((s[31] >> 7) & 1):
        x = _Q - x
    return (x, y)


def _hint(m):
    return int.from_bytes(hashlib.sha512(m).digest(), "little")


def _clamp(h):
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    return a


def ed25519_publickey(seed32):
    if len(seed32) != 32:
        raise ValueError("seed must be 32 bytes")
    a = _clamp(hashlib.sha512(seed32).digest())
    return _encodepoint(_scalarmult(_B, a))


def ed25519_sign(seed32, msg):
    h = hashlib.sha512(seed32).digest()
    a = _clamp(h)
    pub = _encodepoint(_scalarmult(_B, a))
    r = _hint(h[32:] + msg) % _L
    R = _encodepoint(_scalarmult(_B, r))
    S = (r + _hint(R + pub + msg) * a) % _L
    return R + _encodeint(S)


def ed25519_verify(pub32, msg, sig64):
    if len(pub32) != 32 or len(sig64) != 64:
        return False
    try:
        R = _decodepoint(sig64[:32])
        A = _decodepoint(pub32)
        S = _decodeint(sig64[32:])
        if S >= _L:
            return False
        # Reject small-order public key / R (identity and friends):
        # [8]P must not be the identity for a genuine key/signature.
        identity = (0, 1)
        if _scalarmult(A, 8) == identity or \
                _scalarmult(R, 8) == identity:
            return False
        h = _hint(sig64[:32] + pub32 + msg)
        return _scalarmult(_B, S) == _edwards(R, _scalarmult(A, h))
    except Exception:
        return False


# --- Manifest ----------------------------------------------------------
def parse_version(v):
    parts = str(v).strip().lstrip("v").split(".")
    if len(parts) != 3 or not all(
            p.isdigit() and len(p) <= 6 and
            (p == "0" or not p.startswith("0")) for p in parts):
        return None
    return tuple(int(p) for p in parts)


def asset_url(repo, tag, name):
    return f"https://github.com/{repo}/releases/download/{tag}/{name}"


def make_manifest(version, channel, esr, assets, repo=REPO):
    """assets: list of (platform, local_path). Returns manifest dict."""
    if not parse_version(version):
        raise ValueError(f"bad version {version!r}")
    if channel not in ("beta", "stable"):
        raise ValueError(f"bad channel {channel!r}")
    if not parse_version(esr):
        raise ValueError(f"bad ESR version {esr!r}")
    import re as _re
    if not _re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo or ""):
        raise ValueError(f"bad repo {repo!r}")
    tag = f"desktop-v{version}"
    out_assets = []
    for platform, path in assets:
        if platform not in ("windows-x64", "windows-arm64",
                            "linux-x64", "linux-arm64"):
            raise ValueError(f"unknown asset platform {platform!r}")
        name = os.path.basename(path)
        import re as _re
        if not _re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", name) or \
                ".." in name:
            raise ValueError(f"bad asset filename {name!r}")
        with open(path, "rb") as fh:
            data = fh.read()
        out_assets.append({
            "platform": platform,
            "url": asset_url(repo, tag, os.path.basename(path)),
            "sha256": hashlib.sha256(data).hexdigest(),
            "size": len(data),
        })
    return {
        "product": "oxide-desktop",
        "channel": channel,
        "version": version,
        "tag": tag,
        "esr": esr,
        "assets": out_assets,
    }


def validate_manifest(m, *, channel, version, current_version, repo=REPO):
    """Mirror of OxideCore.validateManifest in oxide-native.js."""
    if not isinstance(m, dict):
        return "manifest is not an object"
    if m.get("product") != "oxide-desktop":
        return "wrong product"
    if m.get("channel") != channel:
        return "wrong channel"
    if m.get("version") != version:
        return "version does not match release tag"
    cur, new = parse_version(current_version), parse_version(m.get("version", ""))
    if not cur or not new or new <= cur:
        return "not newer than installed version"
    assets = m.get("assets")
    if not isinstance(assets, list) or not assets:
        return "no assets"
    tag = f"desktop-v{version}"
    for a in assets:
        if not isinstance(a, dict):
            return "bad asset"
        plat = a.get("platform", "")
        if plat not in ("windows-x64", "windows-arm64", "linux-x64", "linux-arm64"):
            return "unknown asset platform"
        url = a.get("url", "")
        prefix = asset_url(repo, tag, "")
        import re as _re
        name = url[len(prefix):] if url.startswith(prefix) else ""
        if not _re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", name) or \
                ".." in name:
            return "asset URL outside this release"
        sha = a.get("sha256", "")
        if len(sha) != 64 or any(c not in "0123456789abcdef" for c in sha):
            return "asset sha256 missing"
        if not (isinstance(a.get("size"), int) and
                not isinstance(a.get("size"), bool) and
                0 < a["size"] <= 2 * 1024 * 1024 * 1024):
            return "asset size missing"
    return None


def verify_signed_manifest(manifest_bytes, sig_b64, pub_b64, **expect):
    """Returns (ok, why). Signature first, then manifest contents."""
    try:
        pub = base64.b64decode(pub_b64)
        sig = base64.b64decode(sig_b64)
    except Exception:
        return False, "signature or public key is not base64"
    if not ed25519_verify(pub, manifest_bytes, sig):
        return False, "signature does not match"
    try:
        m = json.loads(manifest_bytes)
    except Exception:
        return False, "manifest is not valid JSON"
    why = validate_manifest(m, **expect)
    return (why is None), (why or "ok")


# --- CLI ---------------------------------------------------------------
def _read_key_material(value):
    """A key argument is either a file path or literal base64."""
    if value and os.path.isfile(value):
        return open(value).read().strip()
    return (value or "").strip()


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)

    k = sub.add_parser("keygen")
    k.add_argument("--out-prefix", required=True)

    mm = sub.add_parser("make-manifest")
    mm.add_argument("--version", required=True)
    mm.add_argument("--channel", default="beta")
    mm.add_argument("--esr", required=True)
    mm.add_argument("--asset", action="append", required=True,
                    help="platform=path, e.g. windows-x64=oxide-desktop-0.2.0-win64.exe")
    mm.add_argument("--repo", default=REPO)
    mm.add_argument("--out", required=True)

    sg = sub.add_parser("sign")
    sg.add_argument("--key", default=os.environ.get("OXIDE_UPDATE_PRIVATE_KEY_FILE", ""))
    sg.add_argument("--manifest", required=True)
    sg.add_argument("--out", required=True)

    vf = sub.add_parser("verify")
    vf.add_argument("--pubkey", required=True)
    vf.add_argument("--manifest", required=True)
    vf.add_argument("--sig", required=True)
    vf.add_argument("--expect-version", required=True)
    vf.add_argument("--current-version", required=True)
    vf.add_argument("--channel", default="beta")
    vf.add_argument("--repo", default=REPO)

    args = ap.parse_args(argv)

    if args.cmd == "keygen":
        key_path, pub_path = args.out_prefix + ".key", args.out_prefix + ".pub"
        # Ceremony guards: never overwrite an existing update key
        # (installed builds trust only its public half), and never
        # write the private key inside this source tree, where a
        # commit could publish it. Qasim runs keygen once, on his
        # own machine, outside the repo (docs/UPDATER-KEY-CEREMONY.md).
        if os.path.exists(key_path) or os.path.exists(pub_path):
            print("refusing: %s or %s already exists - an update key "
                  "is generated once and never overwritten. Move the "
                  "old files yourself if you truly mean to rotate."
                  % (key_path, pub_path), file=sys.stderr)
            return 2
        tree = os.path.abspath(os.path.join(
            os.path.dirname(__file__), "..", "..", ".."))
        dest = os.path.abspath(key_path)
        if dest == tree or dest.startswith(tree + os.sep):
            print("refusing: private update key must not be written "
                  "inside the Oxide source tree (%s). Run keygen "
                  "from a private folder outside the repo." % tree,
                  file=sys.stderr)
            return 2
        seed = os.urandom(32)
        fd = os.open(key_path,
                     os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(base64.b64encode(seed).decode() + "\n")
        pub = base64.b64encode(ed25519_publickey(seed)).decode()
        with open(pub_path, "w") as f:
            f.write(pub + "\n")
        print(f"private key: {key_path} (keep secret, never commit)")
        print(f"public key:  {pub_path}")
        print(f"oxide.update.publicKey default pref value: {pub}")
        return 0

    if args.cmd == "make-manifest":
        assets = []
        for spec in args.asset:
            platform, _, path = spec.partition("=")
            if not platform or not path:
                ap.error(f"--asset must be platform=path, got {spec!r}")
            assets.append((platform, path))
        manifest = make_manifest(args.version, args.channel, args.esr,
                                 assets, repo=args.repo)
        # Canonical bytes: the signature covers exactly this file.
        data = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode()
        with open(args.out, "wb") as f:
            f.write(data)
        print(f"wrote {args.out} ({len(data)} bytes, tag {manifest['tag']})")
        return 0

    if args.cmd == "sign":
        if not args.key:
            print("no key: pass --key or set OXIDE_UPDATE_PRIVATE_KEY_FILE",
                  file=sys.stderr)
            return 2
        tree = os.path.abspath(os.path.join(
            os.path.dirname(__file__), "..", "..", ".."))
        if os.path.isfile(args.key) and os.path.abspath(
                args.key).startswith(tree + os.sep):
            print("refusing: private update key inside the source "
                  "tree - move it out and rotate if it was ever "
                  "committed or shared.", file=sys.stderr)
            return 2
        if not os.path.isfile(args.key):
            print("refusing: --key must be a key file path, not "
                  "literal key material (argv leaks via process "
                  "lists and shell history).", file=sys.stderr)
            return 2
        seed = base64.b64decode(_read_key_material(args.key))
        data = open(args.manifest, "rb").read()
        sig = base64.b64encode(ed25519_sign(seed, data)).decode()
        with open(args.out, "w") as f:
            f.write(sig + "\n")
        print(f"wrote {args.out}")
        return 0

    if args.cmd == "verify":
        ok, why = verify_signed_manifest(
            open(args.manifest, "rb").read(),
            open(args.sig).read().strip(),
            _read_key_material(args.pubkey),
            channel=args.channel, version=args.expect_version,
            current_version=args.current_version, repo=args.repo)
        print(("OK: " if ok else "REFUSED: ") + why)
        return 0 if ok else 1

    return 2


if __name__ == "__main__":
    sys.exit(main())
