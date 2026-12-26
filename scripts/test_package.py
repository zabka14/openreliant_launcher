"""The tests of package.py, on files made by hand: `python3 scripts/test_package.py`."""

import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path

import package


class PackageTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name, "project")
        self.built = Path(folder.name, "built")
        self.dist = Path(folder.name, "dist")
        self.write(self.root / "README.md", "read me")
        self.write(self.root / "LICENSE", "licence")
        self.write(self.built / "LICENSE-sdl.txt", "SDL's licence")

    def write(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8", newline="\n")

    def test_the_version_is_the_one_of_build_zig_zon(self):
        zon = '.{\n    .version = "0.3.1", // x-release-please-version\n    .minimum_zig_version = "0.17.1",\n}'
        self.assertEqual(package.read_version(zon), "0.3.1")

    def test_a_tag_that_is_not_the_version_is_refused(self):
        package.check_tag("v0.3.1", "0.3.1")
        with self.assertRaises(package.Failure):
            package.check_tag("v0.4.0", "0.3.1")

    def test_a_windows_archive_is_a_zip_with_one_folder(self):
        self.write(self.built / "bin/openreliant-launcher.exe", "program")
        self.write(self.built / "bin/openreliant-launcher.pdb", "not shipped")
        archive = package.pack(self.root, self.built, "windows-aarch64", "0.3.1", self.dist)
        name = "openreliant-launcher-v0.3.1-windows-aarch64"
        self.assertEqual(archive, self.dist / f"{name}.zip")
        with zipfile.ZipFile(archive) as opened:
            self.assertEqual(
                opened.namelist(),
                [f"{name}/{file}" for file in ("LICENSE", "LICENSE-sdl.txt", "README.md", "openreliant-launcher.exe")],
            )
            self.assertEqual(opened.read(f"{name}/openreliant-launcher.exe"), b"program")

    def test_other_archives_keep_the_program_executable(self):
        self.write(self.root / "CHANGELOG.md", "changes")
        self.write(self.built / "bin/openreliant-launcher", "program")
        for target in ("linux-x86_64", "macos-aarch64"):
            archive = package.pack(self.root, self.built, target, "0.3.1", self.dist)
            name = f"openreliant-launcher-v0.3.1-{target}"
            self.assertEqual(archive, self.dist / f"{name}.tar.gz")
            with tarfile.open(archive) as opened:
                modes = {member.name: member.mode for member in opened.getmembers()}
            self.assertEqual(
                modes,
                {
                    f"{name}/CHANGELOG.md": 0o644,
                    f"{name}/LICENSE": 0o644,
                    f"{name}/LICENSE-sdl.txt": 0o644,
                    f"{name}/README.md": 0o644,
                    f"{name}/openreliant-launcher": 0o755,
                },
            )

    def test_an_archive_is_never_made_without_the_licences_or_the_program(self):
        with self.assertRaises(package.Failure):
            package.pack(self.root, self.built, "linux-x86_64", "0.3.1", self.dist)
        self.write(self.built / "bin/openreliant-launcher", "program")
        (self.root / "LICENSE").unlink()
        with self.assertRaises(package.Failure):
            package.pack(self.root, self.built, "linux-x86_64", "0.3.1", self.dist)
        self.write(self.root / "LICENSE", "licence")
        (self.built / "LICENSE-sdl.txt").unlink()
        with self.assertRaises(package.Failure):
            package.pack(self.root, self.built, "linux-x86_64", "0.3.1", self.dist)
        self.assertFalse(self.dist.exists())

    def test_the_checksum_file_lists_the_archives_of_the_version(self):
        self.write(self.dist / "openreliant-launcher-v0.3.1-windows-x86_64.zip", "b")
        self.write(self.dist / "openreliant-launcher-v0.3.1-linux-x86_64.tar.gz", "a")
        self.write(self.dist / "openreliant-launcher-v0.3.0-linux-x86_64.tar.gz", "older")
        listing = package.write_checksums(self.dist, "0.3.1")
        self.assertEqual(listing.name, "openreliant-launcher-v0.3.1-sha256sums.txt")
        a = "ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb"
        b = "3e23e8160039594a33894f6564e1b1348bbd7a0088d42c4acb73eeaed59c009d"
        self.assertEqual(
            listing.read_bytes().decode(),
            f"{a}  openreliant-launcher-v0.3.1-linux-x86_64.tar.gz\n"
            f"{b}  openreliant-launcher-v0.3.1-windows-x86_64.zip\n",
        )

    def test_a_release_that_misses_a_target_is_refused(self):
        self.write(self.dist / "openreliant-launcher-v0.3.1-linux-x86_64.tar.gz", "a")
        with self.assertRaises(package.Failure):
            package.write_checksums(self.dist, "0.3.1", every_target=True)


if __name__ == "__main__":
    unittest.main()
