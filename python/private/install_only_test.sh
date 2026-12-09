#!/usr/bin/env bash

set -euo pipefail

install_tree="$(rlocation "$1")"
archive="$(rlocation "$2")"
test_program="$(rlocation "$3")"
readonly install_tree archive test_program
readonly version="$4"

if [[ -x "$install_tree/bin/python$version" ]]; then
  python="$install_tree/bin/python$version"
elif [[ -f "$install_tree/python.exe" ]]; then
  python="$install_tree/python.exe"
else
  echo "Installed Python executable not found under $install_tree" >&2
  exit 2
fi

exec "$python" -I -S "$test_program" "$archive" "$version"
