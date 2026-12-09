#!/usr/bin/env bash
set -euo pipefail

readonly python="$1"
readonly pyconfig="$2"

PYTHON_JIT=1 "$python" -c '
import _opcode
import sys

assert sys._jit.is_available() and sys._jit.is_enabled()

def hot_loop():
    total = 0
    for i in range(100_000):
        total += i
    return total

assert hot_loop() == 4_999_950_000
executors = []
for offset in range(0, len(hot_loop.__code__.co_code), 2):
    try:
        executor = _opcode.get_executor(hot_loop.__code__, offset)
    except ValueError:
        continue
    if executor is not None:
        executors.append(executor)
assert executors, "hot loop did not create an executor"
assert any(executor.get_jit_code() for executor in executors), "executor has no JIT code"
'

tests=(test.test_sys.TestSysJIT)
# A static LLVM unwinder does not provide the GNU backtrace registry.
if grep -q '^#define _Py_HAVE_LIBGCC_EH_FRAME_REGISTRATION 1$' "$pyconfig"; then
    tests+=(test.test_c_stack_unwind.GnuBacktraceUnwindTests)
fi
PYTHON_JIT=1 "$python" -m unittest -v "${tests[@]}"
