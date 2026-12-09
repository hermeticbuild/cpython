"""Use the static CRT for binaries that run outside the Python installation."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@with_cfg.bzl", "with_cfg")

# LLVM selects the CRT flags and library search paths from the configuration.
# A target's features alone do not change these settings.
_STATIC_CRT = ["-dynamic_link_msvcrt", "static_link_msvcrt"]

# Group the launchers so their paths under Lib/venv/scripts/nt stay intact.
windows_launchers, _launchers = with_cfg(native.filegroup).extend("features", _STATIC_CRT).build()

_build_tool = with_cfg(cc_binary)
_build_tool.extend("features", select({
    "@platforms//os:windows": _STATIC_CRT,
    "//conditions:default": [],
}))
standalone_tool, _tool = _build_tool.build()
