"""Bzlmod extension for selecting CPython source releases."""

load("@bazel_skylib//lib:shell.bzl", "shell")
load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")
load("//python/private:repositories.bzl", "SOURCE_ARCHIVE_VARS", "cpython_source_repository", "is_git_commit")
load("//python/private:versions.bzl", "CPYTHON_RELEASES")

_BUILD_FILE = Label("//:cpython.BUILD.bazel")
_LIBFFI_BUILD_FILE = Label("//:libffi.BUILD.bazel")
_ZSTD_BUILD_FILE = Label("//:zstd.BUILD.bazel")
_JIT_LLVM_BUILD_FILE = Label("//python/private:jit_llvm.BUILD.bazel")

# CPython 3.15's JIT generator uses LLVM 22. These are host tools for
# generating stencils, independent of the LLVM toolchain that builds Python.
_JIT_LLVM_ARCHIVES = {
    "linux_amd64": "379f4a009e873c7dc0a9ef2593dab44d3da48ee5c4f05db1382f8cd18779d26d",
    "linux_arm64": "9ddfbca0cd3fdb90b5c8d6bd35729d4769aca39659892ad5e1b1fb83dd272634",
}

def _pins_impl(ctx):
    ctx.template("update_pins.py", ctx.attr._script, executable = True)
    args = [ctx.attr.remote, ctx.attr.path, json.encode(ctx.attr.branches)]
    ctx.file("BUILD.bazel", """load("@rules_shell//shell:sh_binary.bzl", "sh_binary")

sh_binary(
    name = "update",
    srcs = ["update_pins.py"],
    args = %s,
    visibility = ["//visibility:public"],
)
""" % repr([shell.quote(arg.replace("$", "$$")) for arg in args]))
    return ctx.repo_metadata(reproducible = True)

_pins = repository_rule(
    implementation = _pins_impl,
    attrs = {
        "remote": attr.string(mandatory = True),
        "path": attr.string(mandatory = True),
        "branches": attr.string_list(mandatory = True),
        "_script": attr.label(default = "//python/private:update_pins.py"),
    },
)

def _git_source(ctx, version, remote, pin):
    prefix = "CPYTHON_{}_GIT_".format(version.replace(".", "_"))
    local = ctx.getenv(prefix + "REPO", "")
    ref = ctx.getenv(prefix + "REF", "")
    if local:
        if not local.startswith("/"):
            fail("Set {}REPO to the absolute path of a Git checkout".format(prefix))
        remote = local
        ref = ref or "HEAD"

    # Only an explicit override may select a moving ref. Never interpret an
    # invalid or missing lockfile entry as a branch.
    if ref and not is_git_commit(ref):
        return {"remote": remote, "branch": ref}
    return {"remote": remote, "commit": ref or pin}

def _python_impl(module_ctx):
    requested_versions = {}
    root_requested_versions = {}
    sources = {}
    branches = {}
    git = None
    pins = {}

    for module in module_ctx.modules:
        for tag in module.tags.git:
            if not module.is_root or git != None:
                fail("Only the root module may specify one CPython Git remote")
            if not tag.remote or tag.remote.startswith("-") or tag.lockfile.repo_name:
                fail("Specify a Git remote and a lockfile in the root module")
            git = tag

        for version_tag in module.tags.version:
            version = version_tag.version
            if version not in CPYTHON_RELEASES:
                fail(
                    "Unsupported Python version {version!r}; supported versions are {supported}".format(
                        version = version,
                        supported = ", ".join(sorted(CPYTHON_RELEASES.keys())),
                    ),
                )

            if version_tag.branch:
                if not module.is_root or version not in SOURCE_ARCHIVE_VARS:
                    fail("Only the root module may select Git branches for CPython 3.13 through 3.15")
                if version in branches:
                    fail("CPython {} has more than one Git branch".format(version))
                branches[version] = version_tag.branch
            requested_versions[version] = True
            if module.is_root:
                root_requested_versions[version] = True

        for source_tag in module.tags.source:
            if not module.is_root:
                fail("Only the root module may select a CPython source archive")
            if source_tag.version not in SOURCE_ARCHIVE_VARS:
                fail("Custom source archives require CPython " + ", ".join(SOURCE_ARCHIVE_VARS.keys()))
            if source_tag.version != "3.15" and (
                source_tag.extra_frozen_modules_json != "{}" or
                source_tag.jit_extra_headers or
                source_tag.module_copts_json != "{}"
            ):
                fail("Extra frozen modules, JIT headers and module compiler flags require CPython 3.15")
            if source_tag.version in sources:
                fail("CPython {} has more than one source archive".format(source_tag.version))
            if not source_tag.urls or len(source_tag.sha256) != 64 or any([
                c not in "0123456789abcdef"
                for c in source_tag.sha256.elems()
            ]):
                fail("A custom CPython source requires URLs and a lowercase SHA-256")
            sources[source_tag.version] = source_tag

    if branches and not git:
        fail("A CPython branch requires a git tag with a remote and lockfile")
    if git:
        if not branches:
            fail("Specify a branch on a Python version to use the Git remote")

        # A new consumer must be able to run the updater before any pins exist.
        # Validate the selected commit when its interpreter is fetched.
        path = module_ctx.path(git.lockfile)
        module_ctx.watch(path)
        if path.exists:
            pins = json.decode(module_ctx.read(path))
            if type(pins) != "dict":
                fail("The CPython lockfile must map branch names to Git commit IDs")
        _pins(
            name = "cpython_pins",
            remote = git.remote,
            path = "/".join([part for part in [git.lockfile.package, git.lockfile.name] if part]),
            branches = sorted({branch: True for branch in branches.values()}),
        )

    for version in sources:
        if version in branches:
            fail("CPython {} cannot use both an archive and a Git branch".format(version))
        if version not in root_requested_versions:
            fail("A CPython source archive must have a matching root version tag")

    # CPython 3.15's JIT stencil generator runs with a separate host Python.
    # Make that interpreter available even when consumers only request 3.15.
    if "3.15" in requested_versions:
        requested_versions["3.14"] = True

    if requested_versions:
        # Declare both repositories alongside the Python repositories so their
        # labels resolve even when a consumer selects an older Python version.
        # Bazel only downloads the archive used by a JIT build.
        for platform, sha256 in _JIT_LLVM_ARCHIVES.items():
            http_archive(
                name = "cpython_jit_llvm_" + platform,
                build_file = _JIT_LLVM_BUILD_FILE,
                sha256 = sha256,
                urls = ["https://github.com/hermeticbuild/hermetic-llvm/releases/download/llvm-22.1.4-1/llvm-toolchain-minimal-22.1.4-{}-musl.tar.zst".format(platform.replace("_", "-"))],
            )

        http_archive(
            name = "cpython_libffi",
            build_file = _LIBFFI_BUILD_FILE,
            integrity = "sha256-E4YH3uJovezzdK35FEwA6DnjhUH3XySh/PGLeP2kiy0=",
            patch_args = ["-p1"],
            patches = [
                Label("//python/patches/libffi:clang-cl-aarch64-hfa.patch"),
                Label("//python/patches/libffi:windows-arm64-seh.patch"),
            ],
            strip_prefix = "libffi-3.4.7",
            urls = ["https://github.com/libffi/libffi/releases/download/v3.4.7/libffi-3.4.7.tar.gz"],
        )

        # Keep the Zstandard source and notices independent of the consumer's
        # selected module versions and repository overrides.
        http_archive(
            name = "cpython_zstd",
            build_file = _ZSTD_BUILD_FILE,
            integrity = "sha256-6zPlH0mhXgI5UM14Jcp0pKK0Pbg1SCWsJPwbfuCeb6M=",
            strip_prefix = "zstd-1.5.7",
            urls = ["https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz"],
        )

    for version in sorted(requested_versions.keys()):
        release = CPYTHON_RELEASES[version]
        repository_name = release.repository_name
        source = sources.get(version)
        branch = branches.get(version)
        archive = source or release
        cpython_source_repository(
            name = repository_name,
            build_file = _BUILD_FILE,
            build_details_schema = release.build_details_schema or "",
            cache_tag = release.cache_tag,
            hexversion = release.hexversion,
            major = release.major,
            micro = release.micro,
            minor = release.minor,
            minor_version = release.minor_version,
            needs_deepfreeze = release.needs_deepfreeze,
            patches = release.patches,
            release = release.release,
            release_level = release.release_level,
            resource_field3 = release.resource_field3,
            serial = release.serial,
            sha256 = "" if branch else archive.sha256,
            soabi = release.soabi,
            strip_prefix = "" if branch else archive.strip_prefix,
            supports_isolated_interpreters = release.supports_isolated_interpreters or False,
            urls = [] if branch else archive.urls,
            venv_launcher_kind = release.venv_launcher_kind,
            venv_launcher_runtime_name = release.venv_launcher_runtime_name,
            venv_launcher_source = release.venv_launcher_source,
            venvw_launcher_runtime_name = release.venvw_launcher_runtime_name,
            windows_pyconfig_template = release.windows_pyconfig_template,
            pinned_source = source != None or branch != None,
            extra_frozen_modules_json = source.extra_frozen_modules_json if source else "{}",
            jit_extra_headers = source.jit_extra_headers if source else [],
            module_copts_json = source.module_copts_json if source else "{}",
            **(_git_source(module_ctx, version, git.remote, pins.get(branch, "")) if branch else {})
        )

    root_direct_deps = [
        CPYTHON_RELEASES[version].repository_name
        for version in sorted(root_requested_versions.keys())
    ]
    if git:
        root_direct_deps.append("cpython_pins")
    root_direct_dev_deps = []
    if not module_ctx.root_module_has_non_dev_dependency:
        root_direct_dev_deps = root_direct_deps
        root_direct_deps = []

    return module_ctx.extension_metadata(
        reproducible = True,
        root_module_direct_deps = root_direct_deps,
        root_module_direct_dev_deps = root_direct_dev_deps,
    )

_git = tag_class(
    attrs = {
        "remote": attr.string(mandatory = True),
        "lockfile": attr.label(mandatory = True),
    },
    doc = "Select a Git remote and a JSON file mapping branches to full commit IDs.",
)

_version = tag_class(
    attrs = {
        "branch": attr.string(),
        "version": attr.string(mandatory = True),
    },
    doc = "Selects a supported Python minor version.",
)

_source = tag_class(
    attrs = {
        "version": attr.string(mandatory = True),
        "urls": attr.string_list(mandatory = True),
        "sha256": attr.string(mandatory = True),
        "strip_prefix": attr.string(),
        "extra_frozen_modules_json": attr.string(default = "{}"),
        "jit_extra_headers": attr.string_list(),
        "module_copts_json": attr.string(default = "{}"),
    },
    doc = "Selects a checksum-pinned source archive and its additional build inputs.",
)

python = module_extension(
    implementation = _python_impl,
    tag_classes = {
        "git": _git,
        "source": _source,
        "version": _version,
    },
)
