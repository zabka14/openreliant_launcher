#!/usr/bin/env python3
"""Builds the launcher as the releases do, and packs it into the archives they publish.

  scripts/package.py build linux-x86_64 windows-x86_64   build and pack for these systems
  scripts/package.py checksums                           list the archives' SHA-256

The archives go to dist/, each named for the version in build.zig.zon and its system, with one
folder of the same name in it: the program, the README, the licence, the changelog once there is
one, and the licences of what is linked into the program, which `zig build` installs. A macOS
target takes a Mac (docs/releases.md).
"""

import argparse
import hashlib
import io
import re
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path

PROGRAM = "openreliant-launcher"

# Each system by its name in the archives, with the target Zig builds. An explicit target builds for
# the architecture's baseline processor, so that the program runs on any machine of its kind. The
# Linux programs run from glibc 2.31 on, as OpenReliant's do.
TARGETS = {
    "linux-x86_64": "x86_64-linux-gnu.2.31",
    "linux-aarch64": "aarch64-linux-gnu.2.31",
    "windows-x86_64": "x86_64-windows-gnu",
    "windows-aarch64": "aarch64-windows-gnu",
    "macos-x86_64": "x86_64-macos",
    "macos-aarch64": "aarch64-macos",
}

# The permissions of the files in an archive, whatever the system that packs it.
FILE_MODE = 0o644
PROGRAM_MODE = 0o755


class Failure(Exception):
    """What stops the packing, in words for whoever runs the script."""


def read_version(zon):
    found = re.search(r'^\s*\.version = "([^"]+)"', zon, re.MULTILINE)
    if found is None:
        raise Failure("build.zig.zon has no version")
    return found[1]


def check_tag(tag, version):
    if tag != f"v{version}":
        raise Failure(f"the release is {tag}, but build.zig.zon has the version {version}")


def archive_name(target, version):
    extension = "zip" if target.startswith("windows-") else "tar.gz"
    return f"{PROGRAM}-v{version}-{target}.{extension}"


def pack(root, built, target, version, dist):
    """Packs what `zig build` installed in `built`, and returns the archive's path."""
    program = PROGRAM + (".exe" if target.startswith("windows-") else "")
    notices = sorted(built.glob("LICENSE-*.txt"))
    if not notices:
        raise Failure("the build installed no licence of its libraries")
    files = [root / "README.md", root / "LICENSE", built / "bin" / program, *notices]
    for file in files:
        if not file.is_file():
            raise Failure(f"{file} is missing")
    changelog = root / "CHANGELOG.md"
    if changelog.is_file():
        files.append(changelog)
    files.sort(key=lambda file: file.name)

    dist.mkdir(parents=True, exist_ok=True)
    archive = dist / archive_name(target, version)
    folder = f"{PROGRAM}-v{version}-{target}"
    if archive.suffix == ".zip":
        with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as out:
            for file in files:
                out.write(file, f"{folder}/{file.name}")
    else:
        with tarfile.open(archive, "w:gz") as out:
            for file in files:
                contents = file.read_bytes()
                entry = tarfile.TarInfo(f"{folder}/{file.name}")
                entry.size = len(contents)
                entry.mtime = int(file.stat().st_mtime)
                entry.mode = PROGRAM_MODE if file.name == program else FILE_MODE
                out.addfile(entry, io.BytesIO(contents))
    return archive


def write_checksums(dist, version, every_target=False):
    """Lists the version's archives in `dist` in the format `sha256sum --check` reads."""
    names = sorted(archive_name(target, version) for target in TARGETS)
    missing = [name for name in names if not (dist / name).is_file()]
    if every_target and missing:
        raise Failure(f"missing from {dist}: {', '.join(missing)}")
    if len(missing) == len(names):
        raise Failure(f"{dist} holds no archive of the version {version}")
    listing = dist / f"{PROGRAM}-v{version}-sha256sums.txt"
    lines = [f"{hashlib.sha256((dist / name).read_bytes()).hexdigest()}  {name}\n" for name in names if name not in missing]
    listing.write_bytes("".join(lines).encode())
    return listing


def build(root, zig, target, version, dist):
    # A folder of its own, so that nothing an earlier build left in zig-out gets in.
    with tempfile.TemporaryDirectory() as built:
        command = [zig, "build", "--release=safe", "-Dstrip", f"-Dtarget={TARGETS[target]}", "--prefix", built]
        if subprocess.run(command, cwd=root).returncode != 0:
            raise Failure(f"the build for {target} failed")
        return pack(root, Path(built), target, version, dist)


def main():
    root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description="Builds and packs the launcher as the releases do.")
    parser.add_argument("--tag", help="the release's tag, which has to be build.zig.zon's version")
    commands = parser.add_subparsers(dest="command", required=True)
    build_command = commands.add_parser("build", help="build the launcher and pack it")
    build_command.add_argument("targets", nargs="+", choices=TARGETS, metavar="system", help=", ".join(TARGETS))
    build_command.add_argument("--zig", default="zig", help="the Zig to build with")
    checksums_command = commands.add_parser("checksums", help="list the SHA-256 of the archives in dist/")
    checksums_command.add_argument("--every-target", action="store_true", help="fail if a system's archive is missing")
    options = parser.parse_args()

    dist = root / "dist"
    try:
        version = read_version((root / "build.zig.zon").read_text(encoding="utf-8"))
        if options.tag:
            check_tag(options.tag, version)
        if options.command == "build":
            for target in options.targets:
                print(build(root, options.zig, target, version, dist))
        else:
            print(write_checksums(dist, version, options.every_target))
    except Failure as failure:
        sys.exit(f"package: {failure}")


if __name__ == "__main__":
    main()
