# CPython for Bazel

This module builds selected CPython releases from source and exposes each
selected interpreter as a Bazel repository. The public API uses a CPython
minor version such as `3.13`; the generated repository name replaces the dot
with an underscore, such as `python3_13`.

## Project goal

This project is reproducing the standalone CPython distributions provided by
[python-build-standalone](https://github.com/astral-sh/python-build-standalone)
with hermetic Bazel builds. The build uses official CPython source archives,
target-toolchain checks, and declared Bazel actions; it does not run CPython's
`configure` script or `make`.

The distribution layout and metadata are still being aligned with
python-build-standalone. The current `@python3_XX//:python` targets are complete
build and test runtimes, but they are not yet a compatibility guarantee for
every python-build-standalone archive path or metadata file.

## Select CPython versions

Add the module and select each required CPython version in `MODULE.bazel`:

```starlark
bazel_dep(name = "cpython", version = "<module version>")

python = use_extension("@cpython//python:extensions.bzl", "python")
python.version(version = "3.14")
python.version(version = "3.13")
python.version(version = "3.12")
python.version(version = "3.11")
use_repo(
    python,
    "python3_14",
    "python3_13",
    "python3_12",
    "python3_11",
)
```

The selected interpreters are addressed by their generated repository names:

```starlark
alias(
    name = "python_3_13",
    actual = "@python3_13//:python",
)

alias(
    name = "python_3_12",
    actual = "@python3_12//:python",
)
```

The supported CPython versions are 3.11 through 3.14 and experimental 3.15. Each
`python.version` call selects one CPython minor version. A consumer must also
list the corresponding generated repository in `use_repo` before referring to
it from a label.

## Custom CPython 3.13, 3.14 and 3.15 sources

### Pin Git branches

Select a remote and a lockfile in the root `MODULE.bazel`. Use the same
remote for all versions that specify a branch. Versions without a branch
still use the bundled release or a custom archive.

```starlark
python = use_extension("@cpython//python:extensions.bzl", "python")
python.git(
    remote = "https://github.com/python/cpython.git",
    lockfile = "//:cpython.lock.json",
)
python.version(version = "3.13", branch = "3.13")
python.version(version = "3.14", branch = "3.14")
use_repo(python, "cpython_pins", "python3_13", "python3_14")
```

Export `cpython.lock.json` in the root `BUILD.bazel` with
`exports_files(["cpython.lock.json"])`. Run `bazel run @cpython_pins//:update`
to create or refresh the file. Review and commit the resulting map of branch
names to full Git commit IDs. The updater uses Git and Python 3 on the host.
It leaves the file unchanged if any branch is missing.

Normal builds fetch only the locked commits. They need Git and read access
to the remote on a cache miss. A missing pin fails the build. A branch can
move without changing the build until you run the updater. For a given
version, select either a Git branch or a `python.source` archive.

### Try a local checkout or a pushed branch

For versions configured with Git, use these flags for one build. Each command
leaves the module and lockfile alone. Omit the flags to use the pin again.

```sh
# Build the commit at HEAD in a local checkout.
bazel run --repo_env="CPYTHON_3_13_GIT_REPO=$HOME/src/cpython" @python3_13//:python -- -VV

# Build a branch from the configured remote.
bazel run --repo_env=CPYTHON_3_13_GIT_REF=my-branch @python3_13//:python -- -VV

# Build a different local branch without switching your checkout.
bazel run --repo_env="CPYTHON_3_13_GIT_REPO=$HOME/src/cpython" \
    --repo_env=CPYTHON_3_13_GIT_REF=my-branch @python3_13//:python -- -VV
```

Use an absolute path for `GIT_REPO`. Bazel watches the local branch and
ignores uncommitted edits. `GIT_REF` accepts a branch name or full commit ID.
Bazel can reuse a cached remote branch. To refresh it, run
`bazel fetch --force --repo=@python3_13 --repo_env=CPYTHON_3_13_GIT_REF=my-branch`
before rebuilding. For other versions, change both occurrences of `3_13`
to `3_14` or `3_15`. The 3.15 build still uses the selected 3.14 host.
An explicit `SOURCE_ARCHIVE` takes precedence over Git.

### Use an archive

Version 3.15 is experimental and defaults to 3.15.0a5. To override a Git
pin or a release locally, put the source files at the root of a
tar archive. For example, with the 3.13 repository enabled, run these
commands from the consuming workspace.

```sh
archive=$(mktemp -d)/source.tar.gz
git -C /path/to/cpython archive --format=tar.gz -o "$archive" 3.13
bazel run --repo_env="CPYTHON_3_13_SOURCE_ARCHIVE=$archive" @python3_13//:python -- -V
```

For 3.14 or 3.15, replace `3_13` in both the variable and the label with
`3_14` or `3_15`. The build checks the major and minor versions and reads
the full release from `Include/patchlevel.h`. Custom archives and Git commits skip patches
that apply only to the bundled releases.

A consuming root module can instead select a checksum-pinned source archive:

```starlark
python = use_extension("@cpython//python:extensions.bzl", "python")
python.version(version = "3.15")
python.source(
    version = "3.15",
    urls = ["https://example.com/python-source.tar.gz"],
    sha256 = "<64 lowercase hexadecimal characters>",
    strip_prefix = "python-source",
)
use_repo(python, "python3_15")
```

Only the root module may select a source archive. It must also request the
matching Python version. A local archive overrides the URL for that version.
For 3.15 only, the `source` tag can set `extra_frozen_modules_json`,
`jit_extra_headers` and `module_copts_json` using the formats below.
These settings take precedence over the corresponding `--repo_env` options
and apply to local archives too.

For 3.15 release sources, the build detects the frozen `linecache` module
and the separate JIT entry object and unwind headers. The build also gives
the interpreter loop in `_testinternalcapi` its own JIT entry symbol.
No extra source settings are needed for these changes. GNU backtraces across
JIT frames require a toolchain that links the libgcc frame registration
functions. The default Linux toolchain uses static LLVM libunwind, so it
supports the GDB JIT interface but lacks GNU backtraces across JIT frames.

Custom source trees can request additional frozen modules using
`--repo_env=CPYTHON_3_15_EXTRA_FROZEN_MODULES=<json>`, where the JSON object maps
an output path under `Python/frozen_modules/` to a two-element array of the
module name and source path. For example,
`{"Python/frozen_modules/example.h":["example","Lib/example.py"]}`.
The default is an empty object. Pass the JSON as a single shell argument.

On Linux x86-64 and AArch64 the 3.15 build enables the experimental JIT. Set
`--@python3_15//:cpython_jit=false` to disable it. Custom source trees may set
`CPYTHON_3_15_JIT_EXTRA_HEADERS` to a JSON array of header names to include in
generated stencils, and `CPYTHON_3_15_MODULE_COPTS` to a JSON object mapping
module names to additional compiler-flag arrays. Pass both as Bazel
`--repo_env` values; the defaults are empty.

The JIT generator runs using a separate host CPython 3.14 and pinned LLVM
22.1.4 tools and Clang headers. A root module can use `override_repo` to replace
`cpython_jit_llvm_linux_amd64` and `cpython_jit_llvm_linux_arm64` with its own
minimal LLVM repositories. The generator reads the LLVM major version from
the Clang resource directory. The default interpreter toolchain uses LLVM 22.
The upstream generator warns that LLVM versions other than 21
are unsupported. JIT builds require a Linux x86-64 or AArch64 execution host;
the generator selects its tools for the execution architecture. Selecting 3.15
automatically creates the 3.14 repository for this internal dependency; it
does not need a separate `use_repo` entry.

### Using the fork as a dependency

Bzlmod applies module overrides only from the root module. When using this
fork from another workspace, copy the `python/patches` directory from the
same fork revision into the root workspace and copy the `single_version_override`
and `archive_override` declarations from this fork's `MODULE.bazel` into the
root `MODULE.bazel`. The patch labels in those declarations refer to the
copied files. In particular, the pinned LLVM override and its JIT and PGO
patches are required for the corresponding features. Add a root
`bazel_dep(name = "llvm", version = "0.8.8")` and configure the toolchain
with `--extra_toolchains=@llvm//toolchain:all`; the remaining local toolchain
settings can be copied from this repository's `.bazelrc`.

On POSIX platforms the runtime includes a shared libpython next to the Python
executable. On Linux the pinned LLVM toolchain also supplies the profiling
runtime and accepts Bazel's `--fdo_optimize` for an LLVM profile; producing
the training profile and choosing a workload are the consumer's responsibility.

The LLVM toolchains build each selected CPython release for Linux, macOS, and
Windows on arm64 and x86_64. Windows targets use the MSVC ABI, the hermetic MSVC
runtime, and the hermetic Windows SDK supplied by `windows_support`.

## Integration fixture

[`tests/integration`](tests/integration) is a nested Bzlmod consumer. It selects
Python 3.11 through 3.15 and defines smoke tests for the reported Python version,
standard-library and encoding imports, compiled-module imports, starting a
child interpreter with `subprocess`, and Zstandard on Python 3.14 and 3.15.

The fixture has its own root module, so it repeats the fork's dependency
overrides; keep those declarations in sync when updating the fork's root
`MODULE.bazel`. The fixture reuses the canonical patch files through its
`patches` directory symlink to `../../python/patches`. Its checkout must
preserve symlinks; on Windows this requires Git symlink support and the
necessary operating-system permissions when the repository is checked out.

## Configure check audit

[`tools/configure_checklist.py`](tools/configure_checklist.py) reads the pinned
`configure.ac` files, `pyconfig.h.in` files, generated `pyconfig.h` files, and
`rules_cc_autoconf` manifests. It does not execute `configure`. The generated
[`docs/configure-check-audit.md`](docs/configure-check-audit.md) records every
CPython 3.11, 3.12, 3.13, and 3.14 template symbol for Linux arm64, Linux
x86_64, Darwin arm64, and Darwin x86_64. A probe classification requires a
`rules_cc_autoconf` producer in every generated configuration where the symbol
exists. The classifications and configure decisions that do not emit template
symbols are stored in
[`tools/configure_check_dispositions.json`](tools/configure_check_dispositions.json).

Run `tools/configure_check_audit.sh` to rebuild all 16 generated configurations
and update the audit. CI runs `tools/configure_check_audit.sh --check`. The
`--require-classified` check requires the complete 16-configuration matrix,
validates reviewed expected values, and requires every new template symbol to
have a `rules_cc_autoconf` producer or an explicit reviewed disposition.
