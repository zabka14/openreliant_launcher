# Builds and releases

## Checks on every push

[`tests.yml`](../.github/workflows/tests.yml) runs for each push to any branch, and for each pull
request from a fork:

- it builds the launcher and runs the tests on Linux, macOS and Windows, in Debug and in ReleaseSafe,
  the mode releases are built in;
- it checks the formatting, the repository's files and the packing script;
- it builds the archives of the six targets, as a release does, and keeps them for a week as the run's
  artifacts.

## The archives

| Archive | Built on | Target |
|---|---|---|
| `openreliant-launcher-v<version>-linux-x86_64.tar.gz` | Linux | `x86_64-linux-gnu.2.31` |
| `openreliant-launcher-v<version>-linux-aarch64.tar.gz` | Linux | `aarch64-linux-gnu.2.31` |
| `openreliant-launcher-v<version>-windows-x86_64.zip` | Linux | `x86_64-windows-gnu` |
| `openreliant-launcher-v<version>-windows-aarch64.zip` | Linux | `aarch64-windows-gnu` |
| `openreliant-launcher-v<version>-macos-x86_64.tar.gz` | macOS | `x86_64-macos` |
| `openreliant-launcher-v<version>-macos-aarch64.tar.gz` | macOS | `aarch64-macos` |

Each holds one folder with the archive's name, and in it the program, `README.md`, `LICENSE`,
`CHANGELOG.md` once there is one, and a `LICENSE-*.txt` for each library, font and drawing in the program.
`zig build` installs these licences (`addNotices` in `build.zig`), and puts them in the program for its About screen: a new library adds its own.

`openreliant-launcher-v<version>-sha256sums.txt` lists the SHA-256 of each archive, in the format
`sha256sum --check` reads.

[`scripts/package.py`](../scripts/package.py) makes them in `dist/`, on any system with Python 3 and
Zig. The macOS ones take a Mac, whose SDK SDL needs.

```bash
python3 scripts/package.py build windows-x86_64 linux-x86_64  # --zig <path> if zig isn't on the PATH
python3 scripts/package.py checksums
python3 scripts/test_package.py                               # the script's own tests
```

**Unverified:** the programs for Windows and Linux on aarch64, and for macOS on x86_64, are built but
not started by any check.

The macOS programs are not signed with an Apple certificate, so macOS blocks them once downloaded,
until `xattr -d com.apple.quarantine openreliant-launcher` allows them.

## Making a release

Releases come from [release-please](https://github.com/googleapis/release-please)
([`release.yml`](../.github/workflows/release.yml),
[`release-please-config.json`](../release-please-config.json)).

1. Each push to `main` updates a release pull request, titled `chore(main): release <version>`, with
   the next version and the notes. Both come from the commits on `main`, which are the titles of the
   squash-merged pull requests: `feat`, `fix`, `perf`, `docs` and `revert` are in the notes. The
   first release is 0.1.0. After it and before 1.0, a feature or a breaking change raises the minor
   version, and a fix the patch version.
2. **Merging the release pull request makes the release.** Nothing else does: leave it open for as
   long as there is nothing to release. It updates `CHANGELOG.md`, the version in `build.zig.zon` and
   `.release-please-manifest.json`, then release-please tags the version and publishes the GitHub
   release.
3. The same run builds the six archives, checks that their version is the tag's, and attaches them
   with their checksums. Each archive gets a build provenance attestation, which
   `gh attestation verify <archive> --repo <owner>/<repository>` checks.

For a few minutes the release is out without its archives. When a build fails, it stays so: run the
failed jobs again from the Actions tab.

GitHub doesn't run the checks on the release pull request, because its own token opened it. Run
**Tests** by hand from the Actions tab, on the pull request's branch, before you merge it.

Run by hand from the Actions tab, **Release** builds the archives and publishes nothing.

A line `Release-As: 1.0.0` at the end of a commit's message on `main` sets the next version.

## Repository settings

| Setting | Value | Why |
|---|---|---|
| Actions, General, Workflow permissions: **Allow GitHub Actions to create and approve pull requests** | On | release-please can't open the release pull request without it, and each push to `main` shows a failed **Release** run |
| General, Pull Requests: **Allow squash merging**, default commit message | **Pull request title and description** | The title of a pull request with one commit would otherwise not be the commit on `main` |
| General, Pull Requests: **Allow merge commits**, **Allow rebase merging** | Off | The notes would list each commit of a branch |
| General, Releases: **Enable release immutability** | Off | GitHub refuses the archives once an immutable release is published |

The default permission of the workflows' token stays read only: each job asks for what it needs.
