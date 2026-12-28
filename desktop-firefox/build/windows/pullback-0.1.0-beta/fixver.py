#!/usr/bin/env python3
"""Stamp Oxide identity onto the Windows installer SFX exe (or stub).

The shipped installer is a prebuilt 7-Zip SFX stub
(other-licenses/7zstub/firefox/7zSD.*.sfx, UPX-packed by mach
repackage) + app.tag + 7z archive wrapping the NSIS setup.exe.
Branding the NSIS layer alone therefore leaves the outer exe with
the Firefox box icon, "Mozilla Firefox" extracting title and stock
version strings -- exactly what Qasim saw on 0.1.0 Beta. This tool
fixes the outer layer in place (resources live in the uncompressed
.rsrc section, after the UPX sections):

  * RT_ICON frames replaced with same-pixel-size frames from the
    Oxide .ico (two-pass: RT_ICON type 3 sorts BEFORE
    RT_GROUP_ICON type 14 in the resource directory, so a single
    pass that learns frame sizes from the group never replaces
    anything -- the original bug). Fails loudly if any frame
    cannot be replaced and is not already the Oxide frame.
  * RT_VERSION strings: FileDescription/ProductName/InternalName
    "Oxide Browser Setup", CompanyName "Orin Developers",
    OriginalFilename, LegalCopyright, File/ProductVersion.
  * app.tag verified: Title must be "Oxide Browser Setup" (patch
    it at source before packaging; the tag block cannot grow in
    place). --check reports without writing.

The exe stays UNSIGNED: SmartScreen/UAC will say "Unknown
publisher". Version resources are not a signature and must never
be presented as one; only a code-signing cert / Store MSIX fixes
that (docs/SIGNING-PLAN.md).

Usage:
  fixver.py <installer.exe> [oxide.ico] [--version 0.1.0]
            [--original-filename oxide-desktop-0.1.0-beta-win64.exe]
            [--check]
Exit 0 = Oxide identity verified; 1 = leak/mismatch found.
"""
import argparse
import pathlib
import struct
import sys

TITLE = "Oxide Browser Setup"
COMPANY = "Orin Developers"


class PE:
    def __init__(self, data):
        self.data = bytearray(data)
        if self.data[:2] != b"MZ":
            raise ValueError("not a PE file (no MZ header)")
        pe = struct.unpack_from("<I", self.data, 0x3C)[0]
        if self.data[pe:pe + 4] != b"PE\0\0":
            raise ValueError("not a PE file (no PE signature)")
        nsec = struct.unpack_from("<H", self.data, pe + 6)[0]
        optsize = struct.unpack_from("<H", self.data, pe + 20)[0]
        opt = pe + 24
        magic = struct.unpack_from("<H", self.data, opt)[0]
        dd = opt + (96 if magic == 0x10B else 112)
        self.rsrc_rva, self.rsrc_size = struct.unpack_from(
            "<II", self.data, dd + 2 * 8)
        if not self.rsrc_rva:
            raise ValueError("PE has no resource section")
        self.sections = []
        for i in range(nsec):
            o = opt + optsize + i * 40
            vsize, vaddr, rawsize, rawptr = struct.unpack_from(
                "<IIII", self.data, o + 8)
            self.sections.append((vaddr, vsize, rawptr, rawsize))
        self.base = self.rva2off(self.rsrc_rva)

    def rva2off(self, rva):
        for vaddr, vsize, rawptr, rawsize in self.sections:
            if vaddr <= rva < vaddr + max(vsize, rawsize):
                return rawptr + (rva - vaddr)
        raise ValueError(f"RVA {rva:#x} not in any section")

    def _entries(self, off):
        named, ids = struct.unpack_from("<HH", self.data, off + 12)
        return [struct.unpack_from("<II", self.data, off + 16 + i * 8)
                for i in range(named + ids)]

    def resources(self):
        """Yield (type_id, name_id, lang_id, data_entry_off, off, size)."""
        for type_id, doff in self._entries(self.base):
            if not doff & 0x80000000:
                continue
            for name_id, d2 in self._entries(
                    self.base + (doff & 0x7FFFFFFF)):
                if not d2 & 0x80000000:
                    continue
                for lang_id, d3 in self._entries(
                        self.base + (d2 & 0x7FFFFFFF)):
                    de = self.base + (d3 & 0x7FFFFFFF)
                    drva, dsize = struct.unpack_from(
                        "<II", self.data, de)
                    yield (type_id, name_id, lang_id, de,
                           self.rva2off(drva), dsize)


def ico_frames(path):
    ico = pathlib.Path(path).read_bytes()
    if ico[:4] != b"\x00\x00\x01\x00":
        raise ValueError(f"{path} is not an .ico file")
    frames = {}
    for i in range(struct.unpack_from("<H", ico, 4)[0]):
        w, _h, _cc, _r, _planes, _bpp, size, off = struct.unpack_from(
            "<BBBBHHII", ico, 6 + i * 16)
        frames[w or 256] = ico[off:off + size]
    return frames


def replace_icons(pe, frames):
    """Two-pass RT_ICON replacement. Returns (replaced, already, failed)."""
    # Pass 1: group icon -> {icon_id: (pixel_size, group_entry_off)}
    sizes = {}
    for type_id, _n, _l, _de, off, _size in pe.resources():
        if type_id != 14:  # RT_GROUP_ICON
            continue
        count = struct.unpack_from("<H", pe.data, off + 4)[0]
        for i in range(count):
            e = off + 6 + i * 14
            sizes[struct.unpack_from("<H", pe.data, e + 12)[0]] = (
                pe.data[e] or 256, e)
    if not sizes:
        raise ValueError("no RT_GROUP_ICON resource -- cannot verify icon")
    replaced = already = 0
    failed = []
    # Pass 2: RT_ICON frames.
    for type_id, name_id, _l, de, off, dsize in list(pe.resources()):
        if type_id != 3:  # RT_ICON
            continue
        size_px, group_entry = sizes.get(name_id, (None, None))
        frame = frames.get(size_px)
        if frame is None:
            failed.append(f"icon id {name_id}: no Oxide frame for "
                          f"{size_px}px")
            continue
        if bytes(pe.data[off:off + len(frame)]) == frame and \
                dsize == len(frame):
            already += 1
            continue
        if len(frame) > dsize:
            failed.append(f"icon id {name_id} ({size_px}px): Oxide frame "
                          f"{len(frame)}B does not fit stock slot {dsize}B")
            continue
        pe.data[off:off + dsize] = frame + b"\0" * (dsize - len(frame))
        struct.pack_into("<I", pe.data, de + 4, len(frame))
        if group_entry is not None:
            struct.pack_into("<I", pe.data, group_entry + 8, len(frame))
        replaced += 1
    return replaced, already, failed


def _pad4(b):
    return b + b"\0" * (-len(b) % 4)


def _wstr(s):
    return s.encode("utf-16le") + b"\0\0"


def _string(key, value):
    body = struct.pack("<HHH", 0, len(value) + 1, 1) + _wstr(key)
    body = _pad4(body) + _wstr(value)
    return struct.pack("<H", len(body)) + body[2:]


def build_version_resource(strings, version):
    major, minor, patch = (int(x) for x in version.split("."))
    table_body = struct.pack("<HHH", 0, 0, 1) + _wstr("040904b0")
    table_body = _pad4(table_body)
    for k, v in strings:
        table_body = _pad4(table_body + _string(k, v))
    table = struct.pack("<H", len(table_body)) + table_body[2:]
    sfi_body = _pad4(struct.pack("<HHH", 0, 0, 1)
                     + _wstr("StringFileInfo")) + table
    sfi = struct.pack("<H", len(sfi_body)) + sfi_body[2:]
    var_body = _pad4(struct.pack("<HHH", 0, 4, 0) + _wstr("Translation"))
    var_body += struct.pack("<HH", 0x0409, 0x04B0)
    var = struct.pack("<H", len(var_body)) + var_body[2:]
    vfi_body = _pad4(struct.pack("<HHH", 0, 0, 1)
                     + _wstr("VarFileInfo")) + var
    vfi = struct.pack("<H", len(vfi_body)) + vfi_body[2:]
    filever = (major << 16) | minor
    prodver = (major << 16) | minor
    ffi = struct.pack("<13I", 0xFEEF04BD, 0x00010000, filever, patch << 16,
                      prodver, patch << 16, 0x3F, 0, 0x40004, 1, 0, 0, 0)
    root = _pad4(struct.pack("<HHH", 0, 52, 0)
                 + _wstr("VS_VERSION_INFO")) + ffi
    root = _pad4(root) + sfi
    root = _pad4(root) + vfi
    return struct.pack("<H", len(root)) + root[2:]


def version_strings(version, original_filename):
    return [
        ("CompanyName", COMPANY),
        ("FileDescription", TITLE),
        ("FileVersion", version),
        ("InternalName", TITLE),
        ("LegalCopyright", "© 2026 Orin Developers"),
        ("OriginalFilename", original_filename),
        # ProductName is the brand, not the setup title: the stock
        # 628B version slot cannot fit "Oxide Browser Setup" here
        # plus a long OriginalFilename plus FileVersion, and
        # dropping FileVersion makes Windows show blank version
        # info (verified on 0.1.1). FileDescription keeps the title.
        ("ProductName", "Oxide Browser"),
        ("ProductVersion", version),
    ]


def replace_version(pe, version, original_filename):
    for type_id, _n, _l, _de, off, dsize in pe.resources():
        if type_id != 16:  # RT_VERSION
            continue
        # Stock stub slot is small (628B on 0.1.0): drop optional
        # strings in order until it fits. Required keys (company,
        # product/file description, original filename, product
        # version) are never dropped.
        strings = version_strings(version, original_filename)
        # Never drop FileVersion: without it Windows Explorer /
        # VersionInfo shows every string blank (0.1.1 proof).
        for drop in (None, "LegalCopyright", "InternalName"):
            if drop:
                strings = [kv for kv in strings if kv[0] != drop]
            blob = build_version_resource(strings, version)
            if len(blob) <= dsize:
                break
        if len(blob) > dsize:
            raise ValueError(
                f"version resource {len(blob)}B does not fit stock "
                f"slot {dsize}B; rebuild stub resources instead")
        pe.data[off:off + dsize] = blob + b"\0" * (dsize - len(blob))
        return True
    raise ValueError("no RT_VERSION resource in installer exe")


def read_version_strings(pe):
    out = {}
    for type_id, _n, _l, _de, off, dsize in pe.resources():
        if type_id != 16:
            continue
        text = bytes(pe.data[off:off + dsize]).decode(
            "utf-16le", errors="ignore")
        for key in ("CompanyName", "FileDescription", "FileVersion",
                    "InternalName", "LegalCopyright", "OriginalFilename",
                    "ProductName", "ProductVersion"):
            i = text.find(key)
            if i >= 0:
                rest = text[i + len(key):].lstrip("\0")
                out[key] = rest.split("\0")[0]
    return out


def app_tag_title(data):
    i = data.find(b";!@Install@!")
    if i < 0:
        return None
    end = data.find(b";!@InstallEnd@!", i)
    block = data[i:end if end > i else i + 4096].decode(
        "utf-8", errors="replace")
    title = None
    for line in block.splitlines():
        if line.strip().startswith("Title="):
            title = line.strip()[len("Title="):].strip().strip('"')
    return title


def check(pe, frames, version, original_filename):
    problems = []
    got = read_version_strings(pe)
    required = {"CompanyName", "FileDescription", "OriginalFilename",
                "ProductName", "ProductVersion"}
    for key, want in version_strings(version, original_filename):
        if key in required and got.get(key) != want:
            problems.append(f"version {key}={got.get(key)!r} want {want!r}")
        elif key in got and got[key] != want:
            problems.append(f"version {key}={got.get(key)!r} want {want!r}")
    # Icon frames must byte-match the Oxide frames.
    sizes = {}
    for type_id, _n, _l, _de, off, _s in pe.resources():
        if type_id == 14:
            count = struct.unpack_from("<H", pe.data, off + 4)[0]
            for i in range(count):
                e = off + 6 + i * 14
                sizes[struct.unpack_from("<H", pe.data, e + 12)[0]] = (
                    pe.data[e] or 256)
    seen = 0
    for type_id, name_id, _l, _de, off, dsize in pe.resources():
        if type_id != 3:
            continue
        seen += 1
        frame = frames.get(sizes.get(name_id))
        if frame is None or bytes(pe.data[off:off + dsize]) != frame:
            problems.append(
                f"icon id {name_id} ({sizes.get(name_id)}px) is not "
                "the Oxide frame (Firefox/stock icon leak)")
    if not seen:
        problems.append("no RT_ICON resources found")
    title = app_tag_title(bytes(pe.data))
    if title is not None and title != TITLE:
        problems.append(
            f"app.tag Title={title!r} want {TITLE!r} -- patch "
            "browser/installer/windows/app.tag at source before "
            "packaging (tag block cannot grow in place)")
    return problems


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("exe")
    ap.add_argument("ico", nargs="?",
                    default="build/branding/oxide/firefox.ico")
    ap.add_argument("--version", default="0.1.0")
    ap.add_argument("--original-filename",
                    default="oxide-desktop-0.1.0-beta-win64.exe")
    ap.add_argument("--check", action="store_true",
                    help="verify only, write nothing")
    args = ap.parse_args(argv)

    path = pathlib.Path(args.exe)
    pe = PE(path.read_bytes())
    frames = ico_frames(args.ico)
    if not args.check:
        replaced, already, failed = replace_icons(pe, frames)
        print(f"icon frames: {replaced} replaced, {already} already Oxide")
        if failed:
            for f in failed:
                print(f"ERROR: {f}", file=sys.stderr)
            print("refusing to ship a stock/Firefox installer icon",
                  file=sys.stderr)
            return 1
        replace_version(pe, args.version, args.original_filename)
        # Verify resources in memory before writing. An app.tag leak
        # does not block the icon/version fix, but still fails the
        # final gate below so the build cannot ship with it.
        problems = [p for p in check(pe, frames, args.version,
                                     args.original_filename)
                    if not p.startswith("app.tag")]
        if problems:
            for p in problems:
                print(f"ERROR: {p}", file=sys.stderr)
            return 1
        path.write_bytes(bytes(pe.data))
        print(f"patched {path}: {TITLE} / {COMPANY} / "
              f"{args.original_filename} (unsigned: SmartScreen will "
              "say Unknown publisher)")
    problems = check(PE(path.read_bytes()), frames, args.version,
                     args.original_filename)
    if problems:
        for p in problems:
            print(f"LEAK: {p}", file=sys.stderr)
        return 1
    print(f"verified {path}: Oxide icon + version resources + app.tag")
    return 0


if __name__ == "__main__":
    sys.exit(main())
