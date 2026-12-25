#!/usr/bin/env python3
"""Fetch the compile-time classpath for the native Kotlin sources (android/app/src/main/kotlin).

Resolves the Maven compile-scope closure (POM parents, dependencyManagement, BOM imports) for the
app's Gradle dependencies, downloads AARs and extracts their classes.jar. Also fetches android.jar
from the Android platform package. Everything lands outside the workspace, under /var/tmp/oxide-tools/kt
(a predictable path, so the destination is verified/created as a private
0700 directory owned by this user and anything planted there is refused).

Usage: python3 tools/fetch_android_compile_deps.py [--dest /var/tmp/oxide-tools/kt]
Writes <dest>/classpath.txt (colon-separated jars) for kotlinc -classpath.
"""
import argparse
import hashlib
import io
import os
import re
import stat
import sys
import tempfile
import urllib.request
import zipfile
import xml.etree.ElementTree as ET

REPOS = [
    "https://dl.google.com/dl/android/maven2/",
    "https://repo1.maven.org/maven2/",
]

ROOTS = [
    "androidx.browser:browser:1.8.0",
    "androidx.swiperefreshlayout:swiperefreshlayout:1.1.0",
    "info.guardianproject:tor-android:0.4.9.18.1",
    "androidx.core:core:1.13.1",
    "androidx.biometric:biometric:1.1.0",
    "androidx.fragment:fragment:1.8.5",
    "androidx.exifinterface:exifinterface:1.3.7",
    "androidx.documentfile:documentfile:1.0.1",
]

PLATFORM_ZIP = "https://dl.google.com/android/repository/platform-34-ext7_r03.zip"
# Google publishes no checksum sidecar next to the platform zip, but
# the SDK repository index lists a checksum for every archive. Verify the
# downloaded zip against that index (same dl.google.com origin as the zip).
PLATFORM_REPO_XML = "https://dl.google.com/android/repository/repository2-1.xml"

NS = "{http://maven.apache.org/POM/4.0.0}"

# Size bounds: nothing downloaded, parsed or extracted is unbounded, so a
# compromised endpoint cannot exhaust memory/disk before checksum checks run.
MAX_SIDECAR_BYTES = 64 * 1024
MAX_POM_BYTES = 8 * 1024 * 1024
MAX_REPO_XML_BYTES = 32 * 1024 * 1024
MAX_ARTIFACT_BYTES = 256 * 1024 * 1024
MAX_PLATFORM_ZIP_BYTES = 256 * 1024 * 1024
MAX_ZIP_MEMBER_BYTES = 128 * 1024 * 1024
MAX_ZIP_ENTRIES = 10000
MAX_XML_ELEMENTS = 200000
MAX_ARTIFACTS = 2000

_COORD_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]*$")


def validate_coord(value, what="coordinate"):
    """Maven group/artifact/version from a POM must never reach a file path
    unsanitised: only [A-Za-z0-9_.-], no '..', no leading/trailing dot."""
    if (
        not value
        or len(value) > 200
        or ".." in value
        or value.startswith(".")
        or value.endswith(".")
        or not _COORD_RE.match(value)
    ):
        raise ValueError(f"refusing unsafe Maven {what}: {value!r}")
    return value


def valid_coord(value):
    try:
        validate_coord(value)
        return True
    except ValueError:
        return False


def ensure_private_dir(path):
    """Create path mode 0700, or verify an existing one is ours.

    Predictable paths under /var/tmp are only safe when every component is
    a real (non-symlink) directory owned by this user or root and not
    other-writable (sticky system temp dirs excepted), and the leaf is
    owned by this user; it is tightened to 0700. Anything else fails closed.
    """
    path = os.path.abspath(path)
    parts = [part for part in path.split(os.sep) if part]
    cur = os.sep
    for i, part in enumerate(parts):
        if part in (".", ".."):
            raise RuntimeError(f"refusing unsafe path component in {path}")
        cur = os.path.join(cur, part)
        leaf = i == len(parts) - 1
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            os.mkdir(cur, 0o700)
            st = os.lstat(cur)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
            raise RuntimeError(f"refusing unsafe path (symlink or not a directory): {cur}")
        if st.st_uid not in (os.getuid(), 0):
            raise RuntimeError(f"refusing path owned by uid {st.st_uid}: {cur}")
        if st.st_mode & 0o002 and not st.st_mode & stat.S_ISVTX:
            raise RuntimeError(f"refusing other-writable path: {cur}")
        if leaf:
            if st.st_uid != os.getuid():
                raise RuntimeError(f"refusing destination owned by uid {st.st_uid}: {cur}")
            os.chmod(cur, 0o700)
    return path


def require_owned_file(path):
    """A cached/trusted file must be a regular non-symlink file we own,
    under non-symlink components owned by us/root and not other-writable
    (sticky system temp dirs excepted)."""
    absolute = os.path.abspath(path)
    cur = os.sep
    for part in [c for c in absolute.split(os.sep) if c][:-1]:
        cur = os.path.join(cur, part)
        cst = os.lstat(cur)
        if stat.S_ISLNK(cst.st_mode) or not stat.S_ISDIR(cst.st_mode):
            raise RuntimeError(f"refusing unsafe path component: {cur}")
        if cst.st_uid not in (os.getuid(), 0):
            raise RuntimeError(f"refusing path component owned by uid {cst.st_uid}: {cur}")
        if cst.st_mode & 0o002 and not cst.st_mode & stat.S_ISVTX:
            raise RuntimeError(f"refusing other-writable path component: {cur}")
    st = os.lstat(path)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise RuntimeError(f"refusing unsafe file (symlink or not regular): {path}")
    if st.st_uid != os.getuid():
        raise RuntimeError(f"refusing file owned by uid {st.st_uid}: {path}")
    return st


def atomic_write(path, data):
    """Write via a private temp file in the same directory + rename, so a
    planted symlink at path is replaced, never followed."""
    directory = os.path.dirname(os.path.abspath(path))
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".oxide-write-")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def read_bounded_file(path, max_bytes):
    st = require_owned_file(path)
    if st.st_size > max_bytes:
        raise RuntimeError(f"refusing oversized file ({st.st_size} > {max_bytes}): {path}")
    with open(path, "rb") as f:
        data = f.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise RuntimeError(f"refusing oversized file: {path}")
    return data


def get(url, max_bytes=MAX_ARTIFACT_BYTES):
    if not url.startswith("https://"):
        raise ValueError(f"refusing non-https download: {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "oxide-compile-deps"})
    with urllib.request.urlopen(req, timeout=120) as r:
        length = r.headers.get("Content-Length")
        if length is not None:
            try:
                if int(length) > max_bytes:
                    raise RuntimeError(f"refusing oversized download ({length} > {max_bytes}): {url}")
            except ValueError:
                pass  # unparsable length: the streaming cap below still applies
        chunks = []
        total = 0
        while True:
            chunk = r.read(1024 * 1024)
            if not chunk:
                break
            total += len(chunk)
            if total > max_bytes:
                raise RuntimeError(f"refusing oversized download (> {max_bytes} bytes): {url}")
            chunks.append(chunk)
        return b"".join(chunks)


def parse_xml(data, max_bytes=MAX_POM_BYTES):
    """Bounded XML parse with entity expansion refused outright."""
    if len(data) > max_bytes:
        raise RuntimeError(f"refusing oversized XML ({len(data)} > {max_bytes})")
    lowered = data.lower()
    if b"<!doctype" in lowered or b"<!entity" in lowered:
        raise RuntimeError("refusing XML with DOCTYPE/ENTITY declarations")
    root = ET.fromstring(data)
    if sum(1 for _ in root.iter()) > MAX_XML_ELEMENTS:
        raise RuntimeError("refusing XML with too many elements")
    return root


def read_zip_member(data, member, max_bytes=MAX_ZIP_MEMBER_BYTES):
    """Read one named zip member with entry-count and uncompressed caps."""
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        infos = z.infolist()
        if len(infos) > MAX_ZIP_ENTRIES:
            raise RuntimeError(f"refusing zip with {len(infos)} entries")
        info = z.getinfo(member)
        if info.file_size > max_bytes:
            raise RuntimeError(f"refusing oversized zip member {member} ({info.file_size} > {max_bytes})")
        chunks = []
        total = 0
        with z.open(info) as f:
            while True:
                chunk = f.read(1024 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > max_bytes:
                    raise RuntimeError(f"refusing oversized zip member {member} (> {max_bytes} bytes)")
                chunks.append(chunk)
        return b"".join(chunks)


def checksum_ok(data, sidecar_text, algo):
    """True when data matches the first hex token of a checksum sidecar."""
    tokens = sidecar_text.split()
    if not tokens:
        return False
    expected = tokens[0].strip().lower()
    return hashlib.new(algo, data).hexdigest() == expected


def verify_against_sidecars(data, artifact_urls):
    """verify data against a repository .sha256/.sha1 sidecar.

    Returns True when a sidecar was found and matched, False when a sidecar
    was found and did not match, and None when no sidecar could be fetched.
    """
    saw_sidecar = False
    for url in artifact_urls:
        for algo in ("sha256", "sha1"):
            try:
                sidecar = get(f"{url}.{algo}", MAX_SIDECAR_BYTES).decode("utf-8", "replace")
            except Exception:
                continue
            saw_sidecar = True
            if checksum_ok(data, sidecar, algo):
                return True
    return False if saw_sidecar else None


def _localname(tag):
    return tag.rsplit("}", 1)[-1]


def platform_zip_checksum(xml_bytes, zip_name):
    """(algo, hex) for zip_name from an SDK repository index, or None.

    Namespace-agnostic: finds the <url> naming the archive and reads the
    sibling <checksum> in its <complete> parent. The index's checksum type
    defaults to sha1 when the attribute is absent.
    """
    root = parse_xml(xml_bytes, MAX_REPO_XML_BYTES)
    parents = {child: parent for parent in root.iter() for child in parent}
    for el in root.iter():
        if _localname(el.tag) != "url" or (el.text or "").strip() != zip_name:
            continue
        complete = parents.get(el)
        if complete is None:
            continue
        for child in complete:
            if _localname(child.tag) != "checksum":
                continue
            algo = (child.get("type") or "sha1").strip().lower()
            digest = (child.text or "").strip().lower()
            if algo in ("sha1", "sha256") and re.fullmatch(r"[0-9a-f]+", digest):
                return algo, digest
    return None


def verify_platform_zip(data):
    """fail closed unless the platform zip verifies.

    Tries a checksum sidecar first, then the SDK repository index. Raises
    RuntimeError on mismatch or when no checksum source is available, so an
    unverified zip is never extracted.
    """
    verdict = verify_against_sidecars(data, [PLATFORM_ZIP])
    if verdict is True:
        return
    if verdict is False:
        raise RuntimeError("platform zip checksum mismatch; refusing to use it")
    zip_name = PLATFORM_ZIP.rsplit("/", 1)[-1]
    try:
        found = platform_zip_checksum(get(PLATFORM_REPO_XML, MAX_REPO_XML_BYTES), zip_name)
    except Exception as e:
        raise RuntimeError(
            f"could not fetch/parse SDK repository index to verify {zip_name}: {e}"
        ) from e
    if found is None:
        raise RuntimeError(
            f"no checksum for {zip_name} in SDK repository index; refusing unverified download"
        )
    algo, expected = found
    if hashlib.new(algo, data).hexdigest() != expected:
        raise RuntimeError("platform zip checksum mismatch vs SDK repository index; refusing to use it")


class Repo:
    def __init__(self, cache):
        self.cache = ensure_private_dir(cache)

    def fetch(self, group, artifact, version, ext):
        validate_coord(group, "groupId")
        validate_coord(artifact, "artifactId")
        validate_coord(version, "version")
        validate_coord(ext, "extension")
        max_bytes = MAX_POM_BYTES if ext == "pom" else MAX_ARTIFACT_BYTES
        rel = f"{group.replace('.', '/')}/{artifact}/{version}/{artifact}-{version}.{ext}"
        local = os.path.join(self.cache, rel.replace("/", "__"))
        if os.path.dirname(os.path.abspath(local)) != os.path.abspath(self.cache):
            raise ValueError(f"refusing cache path outside cache dir: {local}")
        urls = [base + rel for base in REPOS]
        if os.path.lexists(local):
            cached = read_bounded_file(local, max_bytes)
            verdict = verify_against_sidecars(cached, urls)
            if verdict is True:
                return cached
            if verdict is False:
                print(f"cache checksum mismatch, refetching {rel}", file=sys.stderr)
                os.unlink(local)
            else:
                raise RuntimeError(
                    f"no checksum sidecar available to verify cached {rel}; "
                    "refusing to trust the cache (delete it or check the network)"
                )
        last = None
        for url in urls:
            try:
                data = get(url, max_bytes)
            except Exception as e:  # try next repo
                last = e
                continue
            verdict = verify_against_sidecars(data, [url])
            if verdict is True:
                atomic_write(local, data)
                return data
            last = RuntimeError(
                f"checksum verification failed for {url}"
                if verdict is False
                else f"no checksum sidecar available for {url}"
            )
        if last is not None:
            print(f"fetch failed for {rel}: {last}", file=sys.stderr)
        return None


def text(el, name):
    if el is None:
        return None
    child = el.find(NS + name)
    return child.text.strip() if child is not None and child.text else None


def parse_pom(repo, group, artifact, version, cache_pom):
    data = repo.fetch(group, artifact, version, "pom")
    if data is None:
        return None
    return parse_xml(data, MAX_POM_BYTES)


def props_of(root):
    props = {}
    p = root.find(NS + "properties")
    if p is not None:
        for c in p:
            props[c.tag.replace(NS, "")] = (c.text or "").strip()
    return props


def subst(value, props):
    if value is None:
        return None
    for _ in range(5):
        value = re.sub(r"\$\{([^}]+)\}", lambda m: props.get(m.group(1), m.group(0)), value)
    return value


class Resolver:
    def __init__(self, repo):
        self.repo = repo
        self.pom_cache = {}
        self.managed = {}  # (g,a) -> version, merged from the chain
        self.jars = {}     # (g,a) -> jar path

    def pom(self, g, a, v):
        key = (g, a, v)
        if key not in self.pom_cache:
            self.pom_cache[key] = parse_pom(self.repo, g, a, v, None)
        return self.pom_cache[key]

    def chain(self, g, a, v):
        """Return [(root, props), ...] from the POM and its parents, child first."""
        out = []
        seen = set()
        cur = (g, a, v)
        while cur and cur not in seen and len(out) < 32:
            if not all(valid_coord(c) for c in cur):
                print(f"skipping unsafe parent coordinate: {cur}", file=sys.stderr)
                break
            seen.add(cur)
            root = self.pom(*cur)
            if root is None:
                break
            props = props_of(root)
            props.setdefault("project.version", cur[2])
            out.append((root, props))
            parent = root.find(NS + "parent")
            if parent is None:
                break
            cur = (text(parent, "groupId"), text(parent, "artifactId"), text(parent, "version"))
        return out

    def managed_versions(self, g, a, v, _depth=0, _seen=None):
        """Collect dependencyManagement versions for a POM chain (child wins), with BOM imports."""
        dm = {}
        if _depth > 10:
            return dm
        _seen = set() if _seen is None else _seen
        if (g, a, v) in _seen:
            return dm
        _seen.add((g, a, v))
        for root, props in reversed(self.chain(g, a, v)):
            self._dm_from(root, props, dm, _depth, _seen)
        return dm

    def _dm_from(self, root, props, dm, _depth=0, _seen=None):
        dmn = root.find(NS + "dependencyManagement")
        if dmn is None:
            return
        deps = dmn.find(NS + "dependencies")
        if deps is None:
            return
        for d in deps.findall(NS + "dependency"):
            dg = subst(text(d, "groupId"), props)
            da = subst(text(d, "artifactId"), props)
            dv = subst(text(d, "version"), props)
            scope = text(d, "scope")
            dtype = text(d, "type")
            if scope == "import" and dtype == "pom" and dg and da and dv \
                    and all(valid_coord(c) for c in (dg, da, dv)):
                bom = self.managed_versions(dg, da, dv, _depth + 1, _seen)
                for k, val in bom.items():
                    dm.setdefault(k, val)
            elif dg and da and dv and all(valid_coord(c) for c in (dg, da, dv)):
                dm[(dg, da)] = dv

    def closure(self, coords):
        result = {}
        queue = list(coords)
        while queue:
            if len(result) > MAX_ARTIFACTS:
                raise RuntimeError(f"refusing dependency closure over {MAX_ARTIFACTS} artifacts")
            g, a, v = queue.pop(0)
            if (g, a) in result:
                continue
            result[(g, a)] = v
            for dg, da, dv in self.compile_deps(g, a, v):
                if (dg, da) not in result:
                    queue.append((dg, da, dv))
        return result

    def compile_deps(self, g, a, v):
        managed = self.managed_versions(g, a, v)
        out = []
        root = self.pom(g, a, v)
        if root is None:
            return out
        for root_i, props in self.chain(g, a, v):
            deps = root_i.find(NS + "dependencies")
            if deps is None:
                continue
            for d in deps.findall(NS + "dependency"):
                scope = text(d, "scope") or "compile"
                optional = (text(d, "optional") or "false") == "true"
                if scope not in ("compile",) or optional:
                    continue
                dg = subst(text(d, "groupId"), props)
                da = subst(text(d, "artifactId"), props)
                dv = subst(text(d, "version"), props) or managed.get((dg, da))
                if dv and dv.startswith("["):
                    dv = dv.strip("[]()").split(",")[0]  # Maven range: take the lower bound
                if dg and dg == "org.jetbrains.kotlin" and da and da.startswith("kotlin-stdlib"):
                    continue  # kotlinc ships its own stdlib; an older one on the classpath conflicts
                if dg and da and dv:
                    if not all(valid_coord(c) for c in (dg, da, dv)):
                        print(f"skipping unsafe dependency coordinate: {dg}:{da}:{dv}", file=sys.stderr)
                        continue
                    out.append((dg, da, dv))
            break  # only the POM that declares deps for this artifact (child); parents are for management
        return out

    def artifact_path(self, g, a, v):
        # Coordinates come from POM text: validate before any path is built
        # from them, and verify the result stays inside the cache directory.
        validate_coord(g, "groupId")
        validate_coord(a, "artifactId")
        validate_coord(v, "version")
        pom = self.pom(g, a, v)
        packaging = text(pom, "packaging") if pom is not None else None
        if packaging == "aar":
            data = self.repo.fetch(g, a, v, "aar")
            if data is None:
                return None
            jar_bytes = read_zip_member(data, "classes.jar")
            out = os.path.join(self.repo.cache, f"{g}.{a}-{v}.classes.jar")
            if os.path.dirname(os.path.abspath(out)) != os.path.abspath(self.repo.cache):
                raise ValueError(f"refusing artifact path outside cache dir: {out}")
            atomic_write(out, jar_bytes)
            return out
        data = self.repo.fetch(g, a, v, "jar")
        if data is None:
            return None
        out = os.path.join(self.repo.cache, f"{g}.{a}-{v}.jar")
        if os.path.dirname(os.path.abspath(out)) != os.path.abspath(self.repo.cache):
            raise ValueError(f"refusing artifact path outside cache dir: {out}")
        atomic_write(out, data)
        return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dest", default="/var/tmp/oxide-tools/kt")
    args = ap.parse_args()
    # Predictable destination: private 0700, ours, no planted symlinks.
    dest = ensure_private_dir(args.dest)
    libs = ensure_private_dir(os.path.join(dest, "libs"))

    repo = Repo(os.path.join(dest, "maven-cache"))
    res = Resolver(repo)
    coords = []
    for c in ROOTS:
        g, a, v = c.split(":")
        coords.append((g, a, v))
    closure = res.closure(coords)
    print(f"resolved {len(closure)} artifacts", file=sys.stderr)

    jars = []
    for (g, a), v in sorted(closure.items()):
        path = res.artifact_path(g, a, v)
        if path is None:
            print(f"MISSING {g}:{a}:{v}", file=sys.stderr)
            continue
        jars.append(path)

    # android.jar from the platform package
    android_jar = os.path.join(libs, "android-34.jar")
    android_jar_hash = android_jar + ".sha256"
    if os.path.lexists(android_jar) and not os.path.lexists(android_jar_hash):
        # a cached jar with no recorded hash was never verified (or
        # the record was removed); do not silently trust it.
        raise RuntimeError(
            "cached android-34.jar has no recorded sha256; refusing to use it "
            "(delete it to refetch a verified copy)"
        )
    if os.path.lexists(android_jar) and os.path.lexists(android_jar_hash):
        # Both must be regular files we own inside the private dest; a
        # planted jar+hash pair in a foreign-owned tree is refused above
        # by ensure_private_dir, and symlinks are refused here.
        jar_data = read_bounded_file(android_jar, MAX_ZIP_MEMBER_BYTES)
        recorded = read_bounded_file(android_jar_hash, MAX_SIDECAR_BYTES).decode("utf-8", "replace")
        if not checksum_ok(jar_data, recorded, "sha256"):
            raise RuntimeError("cached android-34.jar does not match its recorded sha256; refusing to use it")
    if not os.path.lexists(android_jar):
        data = get(PLATFORM_ZIP, MAX_PLATFORM_ZIP_BYTES)
        # verify against a sidecar or the SDK repository index;
        # raises (fail closed) when neither can verify the zip. The jar hash
        # recorded below additionally detects later cache tampering.
        verify_platform_zip(data)
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            names = z.namelist()
            if len(names) > MAX_ZIP_ENTRIES:
                raise RuntimeError(f"refusing platform zip with {len(names)} entries")
            member = next(n for n in names if n.endswith("android-34/android.jar") or n.endswith("android-34-ext7/android.jar"))
        jar_data = read_zip_member(data, member)
        atomic_write(android_jar, jar_data)
        atomic_write(android_jar_hash, (hashlib.sha256(jar_data).hexdigest() + "\n").encode())
    jars.insert(0, android_jar)
    # Flutter embedding (io.flutter.*) from the Flutter engine artifacts; run `flutter precache --android` first.
    flutter_jar = os.environ.get(
        "FLUTTER_EMBEDDING_JAR",
        "/var/tmp/flutter-env/flutter/bin/cache/artifacts/engine/android-arm64-release/flutter.jar",
    )
    if flutter_jar and os.path.lexists(flutter_jar):
        # The default lives in the predictable /var/tmp/flutter-env tree:
        # only trust a regular file we own with safe components.
        try:
            if flutter_jar.startswith("/var/tmp/flutter-env/"):
                ensure_private_dir("/var/tmp/flutter-env")
            require_owned_file(flutter_jar)
            jars.insert(0, flutter_jar)
        except (RuntimeError, OSError) as e:
            print(f"WARNING: refusing untrusted flutter.jar ({e}); io.flutter.* will not resolve", file=sys.stderr)
    else:
        print("WARNING: FLUTTER_EMBEDDING_JAR not set; io.flutter.* will not resolve", file=sys.stderr)

    cp = os.path.join(dest, "classpath.txt")
    atomic_write(cp, ":".join(jars).encode())
    print(f"wrote {cp} with {len(jars)} jars", file=sys.stderr)
    for (g, a), v in sorted(closure.items()):
        print(f"{g}:{a}:{v}")


if __name__ == "__main__":
    main()
