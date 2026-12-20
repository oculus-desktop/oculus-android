#!/usr/bin/env python3
"""A small F-Droid repository signed with a new key:  make-fdroid-fixture.py OUTPUT_DIR
Writes repo/ (what the server would serve), bad-*.jar variants and fingerprint. Needs openssl."""
import base64, hashlib, json, os, struct, subprocess, sys, zipfile, zlib

out = sys.argv[1]
repo = os.path.join(out, "repo")
os.makedirs(os.path.join(repo, "icons"), exist_ok=True)


def run(*argv):
    subprocess.run(argv, check=True, capture_output=True)


def put(name, data):
    with open(os.path.join(repo, name.lstrip("/")), "wb") as f:
        f.write(data)
    return {"name": name, "sha256": hashlib.sha256(data).hexdigest(), "size": len(data)}


def png(r, g, b):
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    rows = (b"\0" + bytes((r, g, b)) * 48) * 48
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 48, 48, 8, 2, 0, 0, 0)) \
        + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def version(package, code, apk_data, **manifest):
    body = {"versionCode": code, "versionName": "%d.0" % code, "usesSdk": {"minSdkVersion": 21}}
    body.update(manifest)
    return {"file": put("/%s_%d.apk" % (package, code), apk_data), "manifest": body}


def package(name, summary, color, versions, updated):
    return {"metadata": {"name": {"en-US": name}, "summary": {"en-US": summary, "de": "Deutsch"},
                         "description": {"en-US": "<p>%s.</p><br>Free &amp; open." % summary},
                         "categories": ["Games" if "game" in summary else "System"], "lastUpdated": updated,
                         "icon": {"en-US": put("/icons/%s.png" % name.split()[0], png(*color))}},
            "versions": {str(i): v for i, v in enumerate(versions)}}


beta = version("org.example.notes", 9, b"beta")
beta["releaseChannels"] = ["Beta"]
index = {"repo": {}, "packages": {
    "org.example.notes": package("Notes", "Write things down", (80, 140, 220), [
        version("org.example.notes", 3, b"notes three"),
        version("org.example.notes", 2, b"notes two"),
        beta,
        version("org.example.notes", 8, b"too new", usesSdk={"minSdkVersion": 34}),
        version("org.example.notes", 7, b"arm only", nativecode=["arm64-v8a"]),
    ], 2000),
    "org.example.blocks": package("Blocks", "A puzzle game", (220, 90, 80),
                                  [version("org.example.blocks", 12, b"blocks", nativecode=["x86_64"])], 3000),
    "org.example.armonly": package("Arm", "Not for this machine", (1, 2, 3),
                                   [version("org.example.armonly", 1, b"arm", nativecode=["armeabi-v7a"])], 1),
    "--bad": package("Bad", "Bad name", (1, 2, 3), [version("x.y", 1, b"x")], 1),
}}
index_file = put("/index-v2.json", json.dumps(index).encode())
index_file["numPackages"] = len(index["packages"])
entry = json.dumps({"timestamp": 5000, "version": 20002, "index": index_file}).encode()

key, cert = os.path.join(out, "key.pem"), os.path.join(out, "cert.pem")
run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "2",
    "-subj", "/CN=Test repository")
der = subprocess.run(["openssl", "x509", "-in", cert, "-outform", "DER"], check=True, capture_output=True).stdout
with open(os.path.join(out, "fingerprint"), "w") as f:
    f.write(hashlib.sha256(der).hexdigest())


def b64(data):
    return base64.b64encode(hashlib.sha256(data).digest()).decode()


manifest = ("Manifest-Version: 1.0\r\n\r\nName: entry.json\r\nSHA-256-Digest: %s\r\n\r\n" % b64(entry)).encode()
sf = ("Signature-Version: 1.0\r\nSHA-256-Digest-Manifest: %s\r\n\r\n" % b64(manifest)).encode()
sf_path, sig_path = os.path.join(out, "CERT.SF"), os.path.join(out, "CERT.RSA")
with open(sf_path, "wb") as f:
    f.write(sf)
run("openssl", "cms", "-sign", "-binary", "-noattr", "-md", "sha256", "-in", sf_path, "-signer", cert, "-inkey", key,
    "-outform", "DER", "-out", sig_path)
with open(sig_path, "rb") as f:
    signature = f.read()


def jar(path, entry=entry, manifest=manifest, sf=sf, signature=signature):
    with zipfile.ZipFile(path, "w") as z:
        for name, data in (("META-INF/MANIFEST.MF", manifest), ("META-INF/CERT.SF", sf),
                           ("META-INF/CERT.RSA", signature), ("entry.json", entry)):
            if data is not None:
                z.writestr(name, data)


jar(os.path.join(repo, "entry.jar"))
changed = entry.replace(b"5000", b"6000")
jar(os.path.join(out, "bad-contents.jar"), entry=changed)
forged = manifest.replace(b64(entry).encode(), b64(changed).encode())
jar(os.path.join(out, "bad-manifest.jar"), entry=changed, manifest=forged)
jar(os.path.join(out, "bad-signature.jar"), entry=changed, manifest=forged,
    sf=sf.replace(b64(manifest).encode(), b64(forged).encode()))
jar(os.path.join(out, "bad-unsigned.jar"), signature=None)
