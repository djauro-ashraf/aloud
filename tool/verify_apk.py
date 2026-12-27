#!/usr/bin/env python3
"""Checks that a built APK can actually create its ML Kit components.

Usage: python3 tool/verify_apk.py path/to/app.apk

Compiling is not enough: R8 runs only in release builds and can strip the
constructors ML Kit calls by reflection, which surfaces much later as
MissingPluginException on the device. This reads the APK itself and fails if
any registrar named in the manifest has no no-argument constructor, or if a
feature the app relies on has no registrar. Standard library only.
"""
import re
import struct
import sys
import zipfile

# Packages whose registrar the app's features depend on (matched by prefix, so
# an ML Kit upgrade that renames a registrar class does not break the check).
REQUIRED = (
    "com.google.mlkit.common.",
    "com.google.mlkit.nl.translate.",
    "com.google.mlkit.nl.languageid.",
    "com.google.mlkit.vision.text.",
)
PREFIX = "com.google.firebase.components:"


def manifest_registrars(data):
    """Registrar class names from the binary AndroidManifest string pool."""
    names = set()
    for encoding in ("utf-16-le", "utf-8"):
        for offset in (0, 1):
            text = data[offset:].decode(encoding, errors="ignore")
            names.update(re.findall(re.escape(PREFIX) + r"([A-Za-z0-9_.$]+)", text))
    return names


def uleb128(buf, pos):
    value = shift = 0
    while True:
        byte = buf[pos]
        pos += 1
        value |= (byte & 0x7F) << shift
        if byte < 0x80:
            return value, pos
        shift += 7


def dex_classes(dex):
    """Maps class name -> True if it declares a no-argument constructor."""
    u32 = lambda o: struct.unpack_from("<I", dex, o)[0]
    u16 = lambda o: struct.unpack_from("<H", dex, o)[0]
    string_ids_off, type_ids_off = u32(0x3C), u32(0x44)
    proto_ids_off, method_ids_off = u32(0x4C), u32(0x5C)
    class_defs_size, class_defs_off = u32(0x60), u32(0x64)

    def string(index):
        pos = u32(string_ids_off + 4 * index)
        _, pos = uleb128(dex, pos)
        return dex[pos:dex.index(b"\0", pos)].decode("utf-8", errors="replace")

    def type_name(index):
        return string(u32(type_ids_off + 4 * index))

    def is_noarg_init(method_index):
        base = method_ids_off + 8 * method_index
        if string(u32(base + 4)) != "<init>":
            return False
        proto = proto_ids_off + 12 * u16(base + 2)
        return type_name(u32(proto + 4)) == "V" and u32(proto + 8) == 0

    classes = {}
    for i in range(class_defs_size):
        base = class_defs_off + 32 * i
        name = type_name(u32(base))[1:-1].replace("/", ".")
        data_off = u32(base + 24)
        found = False
        if data_off:
            pos = data_off
            counts = []
            for _ in range(4):
                n, pos = uleb128(dex, pos)
                counts.append(n)
            for _ in range(counts[0] + counts[1]):  # fields
                _, pos = uleb128(dex, pos)
                _, pos = uleb128(dex, pos)
            index = 0  # direct methods (constructors live here)
            for _ in range(counts[2]):
                diff, pos = uleb128(dex, pos)
                index += diff
                _, pos = uleb128(dex, pos)
                _, pos = uleb128(dex, pos)
                found = found or is_noarg_init(index)
        classes[name] = found
    return classes


def verify(apk_path, required=REQUIRED):
    """Returns a list of problems; empty means the APK is fine."""
    with zipfile.ZipFile(apk_path) as apk:
        registrars = manifest_registrars(apk.read("AndroidManifest.xml"))
        classes = {}
        for entry in apk.namelist():
            if re.fullmatch(r"classes\d*\.dex", entry):
                classes.update(dex_classes(apk.read(entry)))
    problems = []
    for package in required:
        if not any(name.startswith(package) for name in registrars):
            problems.append(f"{package}*: no registrar listed in AndroidManifest.xml")
    for name in sorted(registrars):
        if name not in classes:
            problems.append(f"{name}: class is missing from the dex files")
        elif not classes[name]:
            problems.append(f"{name}: no-argument constructor was stripped (check proguard-rules.pro)")
    return problems


def main(argv):
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    problems = verify(argv[1])
    if problems:
        print(f"APK check FAILED: {argv[1]}")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print(f"APK check passed: {argv[1]}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
