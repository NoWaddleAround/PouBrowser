#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'find "$scratch" -depth -delete' EXIT
mkdir "$scratch/fixtures"

python3 - "$scratch" <<'PY'
import io
from pathlib import Path
import stat
import struct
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
    Scripts/test-extension-package.swift -o "$scratch/test"
env -i PATH=/usr/bin:/bin HOME="$scratch" TMPDIR="$scratch/fixtures" "$scratch/test" "$scratch/"*.zip
