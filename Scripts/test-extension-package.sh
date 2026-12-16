#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'find "$scratch" -depth -delete' EXIT
mkdir "$scratch/fixtures"

python3 - "$scratch" <<'PY'
import hashlib
import io
import json
from pathlib import Path
import stat
import struct
import subprocess
import sys
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo
import zlib

scratch = Path(sys.argv[1])
fixture = Path("Scripts/extension-test")
files = sorted(path for path in fixture.iterdir() if path.is_file() and path.suffix != ".md")

for name, prefix, compression in [("stored", "", ZIP_STORED), ("wrapped", "Extension/", ZIP_DEFLATED)]:
    with ZipFile(scratch / f"{name}.zip", "w", compression) as archive:
        for path in files:
            archive.write(path, prefix + path.name)

class DOSName(ZipInfo):
    def _encodeFilenameFlags(self):
        return self.filename.encode("cp437"), self.flag_bits

with ZipFile(scratch / "cp437.zip", "w", ZIP_DEFLATED) as archive:
    for path in files:
        archive.write(path, path.name)
    archive.writestr(DOSName("assets/café.txt"), "dummy")

def varint(number):
    encoded = bytearray()
    while number >= 128:
        encoded.append((number & 127) | 128)
        number >>= 7
    return bytes(encoded) + bytes([number])

def field(number, data):
    return varint(number * 8 + 2) + varint(len(data)) + data

def crx(name, algorithm, proof_field):
    key = scratch / f"{name}.pem"
    parameters = ["-pkeyopt", "rsa_keygen_bits:2048"] if algorithm == "RSA" else ["-pkeyopt", "ec_paramgen_curve:prime256v1"]
    subprocess.run(["openssl", "genpkey", "-algorithm", algorithm, *parameters, "-out", key],
                   check=True, stderr=subprocess.DEVNULL)
    public = subprocess.check_output(["openssl", "pkey", "-in", key, "-pubout", "-outform", "DER"])
    extension_id = hashlib.sha256(public).digest()[:16]
    archive = (scratch / "stored.zip").read_bytes()

    def package(signed_id, archive):
        signed = field(1, signed_id)
        message = b"CRX3 SignedData\0" + struct.pack("<I", len(signed)) + signed + archive
        signature = subprocess.check_output(["openssl", "dgst", "-sha256", "-sign", key], input=message)
        header = field(proof_field, field(1, public) + field(2, signature)) + field(10000, signed)
        return b"Cr24" + struct.pack("<II", 3, len(header)) + header + archive

    valid = package(extension_id, archive)
    (scratch / f"{name}.crx").write_bytes(valid)
    if name == "rsa":
        (scratch / "tampered.crx").write_bytes(valid[:-1] + bytes([valid[-1] ^ 1]))
        (scratch / "wrong-id.crx").write_bytes(package(bytes([extension_id[0] ^ 1]) + extension_id[1:], archive))
        (scratch / "bad-length.crx").write_bytes(valid[:8] + b"\xff" * 4 + valid[12:])
        renamed = io.BytesIO()
        with ZipFile(renamed, "w", ZIP_STORED) as update:
            manifest = json.loads((fixture / "manifest.json").read_text())
            update.writestr("manifest.json", json.dumps(dict(manifest, name="Renamed signed extension", version="2.0")))
            for path in files:
                if path.name != "manifest.json":
                    update.write(path, path.name)
        (scratch / "rsa-update.crx").write_bytes(package(extension_id, renamed.getvalue()))

crx("rsa", "RSA", 2)
crx("p256", "EC", 3)

with ZipFile(scratch / "unicode-field.zip", "w", ZIP_DEFLATED) as archive:
    for path in files:
        archive.write(path, path.name)
    entry = ZipInfo("assets/cafe.txt")
    field = struct.pack("<BI", 1, zlib.crc32(entry.filename.encode("ascii"))) + "assets/café.txt".encode()
    entry.extra = struct.pack("<HH", 0x7075, len(field)) + field
    archive.writestr(entry, "dummy")

class Stream(io.BytesIO):
    def seekable(self):
        return False

    def seek(self, offset, whence=0):
        raise io.UnsupportedOperation("stream")

stream = Stream()
with ZipFile(stream, "w", ZIP_DEFLATED) as archive:
    for path in files:
        archive.writestr(path.name, path.read_bytes())
(scratch / "streamed.zip").write_bytes(stream.getvalue())

for name in ("links", "ambiguous", "normalized", "depth", "size"):
    with ZipFile(scratch / f"{name}.zip", "w", ZIP_DEFLATED) as archive:
        archive.write(fixture / "manifest.json", "manifest.json")
        if name == "links":
            alias = ZipInfo("alias.js")
            alias.create_system = 3
            alias.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(alias, "manifest.json")
        elif name == "ambiguous":
            archive.writestr("same/a.txt", "dummy")
            archive.writestr("Same/b.txt", "dummy")
        elif name == "normalized":
            archive.writestr("é/a.txt", "dummy")
            archive.writestr("e\u0301/b.txt", "dummy")
        elif name == "depth":
            archive.writestr("/".join(["folder"] * 32 + ["entry.txt"]), "dummy")
        else:
            block = b"\0" * (1024 * 1024)
            with archive.open("large.txt", "w") as payload:
                for _ in range(129):
                    payload.write(block)

stored = bytearray((scratch / "stored.zip").read_bytes())
marker = stored.find(b"Test extension")
if marker == -1:
    marker = stored.find(b"PouBrowser Test")
assert marker != -1
stored[marker] ^= 1
(scratch / "corrupt.zip").write_bytes(stored)

metadata = b"metadata fixture bytes"
with ZipFile(scratch / "corrupt-metadata.zip", "w", ZIP_STORED) as archive:
    archive.write(fixture / "manifest.json", "manifest.json")
    archive.writestr(".DS_Store", metadata)
corrupt = scratch / "corrupt-metadata.zip"
data = corrupt.read_bytes()
assert metadata in data
corrupt.write_bytes(data.replace(metadata, b"Metadata fixture bytes", 1))
PY

/usr/bin/ditto -ck --sequesterRsrc --keepParent Scripts/extension-test "$scratch/finder-style.zip"

xcrun swiftc -parse-as-library -module-cache-path "$scratch" \
    ios/Ruhe/Language.swift ios/Ruhe/WebExtensionPackage.swift ios/Ruhe/WebExtensionZIP.swift \
    ios/Ruhe/WebExtensionCRX.swift ios/Ruhe/WebExtensionUpdate.swift ios/Ruhe/ChromeWebStore.swift \
    Scripts/test-extension-package.swift -o "$scratch/test"
env -i PATH=/usr/bin:/bin HOME="$scratch" TMPDIR="$scratch/fixtures" "$scratch/test" "$scratch/"*.zip "$scratch/"*.crx
