#!/usr/bin/env python3
"""Fetch the compile-time classpath for the native Kotlin sources (android/app/src/main/kotlin).

Resolves the Maven compile-scope closure (POM parents, dependencyManagement, BOM imports) for the
app's Gradle dependencies, downloads AARs and extracts their classes.jar. Also fetches android.jar
from the Android platform package. Everything lands outside the workspace, under /var/tmp/oxide-tools/kt.

Usage: python3 tools/fetch_android_compile_deps.py [--dest /var/tmp/oxide-tools/kt]
Writes <dest>/classpath.txt (colon-separated jars) for kotlinc -classpath.
"""
import argparse
import hashlib
import io
import os
import re
import sys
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


def get(url):
    if not url.startswith("https://"):
        raise ValueError(f"refusing non-https download: {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "oxide-compile-deps"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()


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
                sidecar = get(f"{url}.{algo}").decode("utf-8", "replace")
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
    root = ET.fromstring(xml_bytes)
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
        found = platform_zip_checksum(get(PLATFORM_REPO_XML), zip_name)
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
        self.cache = cache
        os.makedirs(cache, exist_ok=True)

    def fetch(self, group, artifact, version, ext):
        rel = f"{group.replace('.', '/')}/{artifact}/{version}/{artifact}-{version}.{ext}"
        local = os.path.join(self.cache, rel.replace("/", "__"))
        urls = [base + rel for base in REPOS]
        if os.path.exists(local):
            with open(local, "rb") as f:
                cached = f.read()
            verdict = verify_against_sidecars(cached, urls)
            if verdict is True:
                return cached
            if verdict is False:
                print(f"cache checksum mismatch, refetching {rel}", file=sys.stderr)
                os.remove(local)
            else:
                raise RuntimeError(
                    f"no checksum sidecar available to verify cached {rel}; "
                    "refusing to trust the cache (delete it or check the network)"
                )
        last = None
        for url in urls:
            try:
                data = get(url)
            except Exception as e:  # try next repo
                last = e
                continue
            verdict = verify_against_sidecars(data, [url])
            if verdict is True:
                with open(local, "wb") as f:
                    f.write(data)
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
    return ET.fromstring(data)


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
        while cur and cur not in seen:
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

    def managed_versions(self, g, a, v):
        """Collect dependencyManagement versions for a POM chain (child wins), with BOM imports."""
        dm = {}
        for root, props in reversed(self.chain(g, a, v)):
            self._dm_from(root, props, dm)
        return dm

    def _dm_from(self, root, props, dm):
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
            if scope == "import" and dtype == "pom" and dg and da and dv:
                bom = self.managed_versions(dg, da, dv)
                for k, val in bom.items():
                    dm.setdefault(k, val)
            elif dg and da and dv:
                dm[(dg, da)] = dv

    def closure(self, coords):
        result = {}
        queue = list(coords)
        while queue:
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
                if dg and dg == "org.jetbrains.kotlin" and da.startswith("kotlin-stdlib"):
                    continue  # kotlinc ships its own stdlib; an older one on the classpath conflicts
                if dg and da and dv:
                    out.append((dg, da, dv))
            break  # only the POM that declares deps for this artifact (child); parents are for management
        return out

    def artifact_path(self, g, a, v):
        pom = self.pom(g, a, v)
        packaging = text(pom, "packaging") if pom is not None else None
        if packaging == "aar":
            data = self.repo.fetch(g, a, v, "aar")
            if data is None:
                return None
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                jar_bytes = z.read("classes.jar")
            out = os.path.join(self.repo.cache, f"{g}.{a}-{v}.classes.jar")
            with open(out, "wb") as f:
                f.write(jar_bytes)
            return out
        data = self.repo.fetch(g, a, v, "jar")
        if data is None:
            return None
        out = os.path.join(self.repo.cache, f"{g}.{a}-{v}.jar")
        with open(out, "wb") as f:
            f.write(data)
        return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dest", default="/var/tmp/oxide-tools/kt")
    args = ap.parse_args()
    dest = args.dest
    libs = os.path.join(dest, "libs")
    os.makedirs(libs, exist_ok=True)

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
    if os.path.exists(android_jar) and not os.path.exists(android_jar_hash):
        # a cached jar with no recorded hash was never verified (or
        # the record was removed); do not silently trust it.
        raise RuntimeError(
            "cached android-34.jar has no recorded sha256; refusing to use it "
            "(delete it to refetch a verified copy)"
        )
    if os.path.exists(android_jar) and os.path.exists(android_jar_hash):
        with open(android_jar, "rb") as f:
            jar_data = f.read()
        with open(android_jar_hash) as f:
            recorded = f.read()
        if not checksum_ok(jar_data, recorded, "sha256"):
            raise RuntimeError("cached android-34.jar does not match its recorded sha256; refusing to use it")
    if not os.path.exists(android_jar):
        data = get(PLATFORM_ZIP)
        # verify against a sidecar or the SDK repository index;
        # raises (fail closed) when neither can verify the zip. The jar hash
        # recorded below additionally detects later cache tampering.
        verify_platform_zip(data)
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            member = next(n for n in z.namelist() if n.endswith("android-34/android.jar") or n.endswith("android-34-ext7/android.jar"))
            jar_data = z.read(member)
            with open(android_jar, "wb") as f:
                f.write(jar_data)
        with open(android_jar_hash, "w") as f:
            f.write(hashlib.sha256(jar_data).hexdigest() + "\n")
    jars.insert(0, android_jar)
    # Flutter embedding (io.flutter.*) from the Flutter engine artifacts; run `flutter precache --android` first.
    flutter_jar = os.environ.get(
        "FLUTTER_EMBEDDING_JAR",
        "/var/tmp/flutter-env/flutter/bin/cache/artifacts/engine/android-arm64-release/flutter.jar",
    )
    if flutter_jar and os.path.exists(flutter_jar):
        jars.insert(0, flutter_jar)
    else:
        print("WARNING: FLUTTER_EMBEDDING_JAR not set; io.flutter.* will not resolve", file=sys.stderr)

    cp = os.path.join(dest, "classpath.txt")
    with open(cp, "w") as f:
        f.write(":".join(jars))
    print(f"wrote {cp} with {len(jars)} jars", file=sys.stderr)
    for (g, a), v in sorted(closure.items()):
        print(f"{g}:{a}:{v}")


if __name__ == "__main__":
    main()
