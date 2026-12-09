"""Run CPython's stencil generator using declared Bazel inputs."""

import argparse
import json
import os
from pathlib import Path
import re
import runpy
import shlex
import sys

parser = argparse.ArgumentParser()
parser.add_argument("--script", required=True, type=Path)
parser.add_argument("--output", required=True, type=Path)
parser.add_argument("--pyconfig", required=True, type=Path)
parser.add_argument("--tools", required=True, type=Path)
parser.add_argument("--glibc", required=True, type=Path)
parser.add_argument("--kernel", required=True, type=Path)
parser.add_argument("--resource", required=True, type=Path)
parser.add_argument("--extra-headers", required=True, type=Path)
parser.add_argument("--target", required=True)
args = parser.parse_args()

output = args.output.resolve()
output.mkdir(parents=True, exist_ok=True)
script = args.script.resolve()
sys.path.insert(0, str(script.parent))
os.environ["PATH"] = str(args.tools.resolve())
os.environ["PYTHONDONTWRITEBYTECODE"] = "1"
sys.dont_write_bytecode = True
# CPython's generator uses one clang process per reported CPU. Limit this
# single Bazel action so it does not consume the entire host.
os.cpu_count = lambda: 4

import _targets
import _llvm

_run_llvm = _llvm.run


async def _run_tool(tool, arguments, **kwargs):
    if tool == "clang":
        # Avoid host GCC discovery when compiling and assembling stencils.
        arguments = ["--gcc-toolchain=/dev/null", *arguments]
    if tool == "llvm-dwarfdump" and arguments[:1] == ["--eh-frame"]:
        # Minimal LLVM exposes frame data through objdump. Restore register
        # names for CPython's checks of the active frame and saved registers.
        frames = await _run_llvm("llvm-objdump", ["--dwarf=frames", *arguments[1:]], **kwargs)
        registers = _targets.get_target(args.target).unwind.register_numbers
        names = {number: name for name, number in registers.items()}
        return re.sub(r"\breg(\d+)\b", lambda m: names.get(int(m[1]), m[0].upper()), frames)
    return await _run_llvm(tool, arguments, **kwargs)


_llvm.run = _run_tool
cflags = [
    "-nostdinc",
    "-isystem", str(args.glibc.resolve()),
    "-isystem", str(args.kernel.resolve()),
    "-isystem", str(args.resource.resolve() / "include"),
]
sys.argv = [
    str(script), args.target,
    "--output-dir", str(output),
    "--pyconfig-dir", str(args.pyconfig.resolve().parent),
    "--llvm-version", args.resource.resolve().name,
    "--cflags", shlex.join(cflags),
]
runpy.run_path(str(script), run_name="__main__")

# Bazel needs stable output names. Drop the digest and command comments
# because they contain absolute paths to the build tools.
stems = ["jit_stencils"]
shim = output / f"jit_shim-{args.target}.o"
if shim.exists():
    shim.rename(output / "jit_shim.pic.o")
    stems.append("jit_unwind_info")

for stem in stems:
    platform_header = output / f"{stem}-{args.target}.h"
    target_header = output / f"{stem}_target.h"
    lines = [line for line in platform_header.read_text().splitlines()[1:] if not line.startswith("// $ ")]
    if stem == "jit_stencils":
        headers = json.loads(args.extra_headers.read_text())
        if not isinstance(headers, list):
            raise ValueError("extra JIT headers must be a JSON array")
        for header in reversed(headers):
            if not isinstance(header, str) or not re.fullmatch(r"[A-Za-z0-9_./-]+\.h", header) or ".." in header or header.startswith("/"):
                raise ValueError(f"invalid extra JIT header: {header!r}")
            lines.insert(0, f'#include "{header}"')
    target_header.write_text("\n".join(lines) + "\n")
    platform_header.unlink()
    dispatcher = output / f"{stem}.h"
    content = dispatcher.read_text().replace(platform_header.name, target_header.name)
    dispatcher.write_text("\n".join(line for line in content.split("\n") if not line.startswith("// $ ")))
