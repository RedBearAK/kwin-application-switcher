#!/usr/bin/env bash

# Checks that the packaged KWin script (.kwinscript) in the repo root matches
# the tree: one package, named for the version in metadata.json, byte-identical
# to a fresh build, with only the expected files inside, and named in README.md.
# Needs Python 3 (python3) besides bash.
#
# Usage: package_test.sh <repo path>

set -u

repo_path="${1:-}"
if [ -z "${repo_path}" ] || [ ! -f "${repo_path}/tools/build_kwinscript.py" ]; then
    echo "usage: package_test.sh <repo path>  (no tools/build_kwinscript.py found in '${repo_path}')" >&2
    exit 2
fi
repo_path=$(cd "${repo_path}" && pwd)

if ! command -v python3 &> /dev/null; then
    echo "package_test: FAIL (this test needs Python 3, and 'python3' was not found)"
    exit 1
fi

build_tool="${repo_path}/tools/build_kwinscript.py"
rebuild_hint="rebuild it with: ./tools/build_kwinscript.py"

temp_root=$(mktemp -d "${TMPDIR:-/tmp}/package_test.XXXXXX") || exit 2
cleanup() {
    case "${temp_root}" in
        */package_test.*) rm -rf "${temp_root}" ;;
    esac
}
trap cleanup EXIT

failures=0
report() {
    local check="$1"
    shift
    if [ "$#" -eq 0 ]; then
        echo "${check}: PASS"
    else
        failures=$((failures + 1))
        echo "${check}: FAIL ($*)"
    fi
}

version=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["KPlugin"]["Version"])' \
    "${repo_path}/metadata.json") || version=""
expected_name="application-switcher_v${version}.kwinscript"
committed_package="${repo_path}/${expected_name}"


# onePackage: exactly one package in the repo root, named for the current version
shopt -s nullglob
packages=("${repo_path}"/application-switcher_v*.kwinscript)
shopt -u nullglob
if [ -z "${version}" ]; then
    report onePackage "no version found in metadata.json"
elif [ "${#packages[@]}" -ne 1 ]; then
    report onePackage "found ${#packages[@]} package files, expected only '${expected_name}'"
elif [ "${packages[0]}" != "${committed_package}" ]; then
    report onePackage "found '$(basename "${packages[0]}")', expected '${expected_name}'; ${rebuild_hint}"
else
    report onePackage
fi


# packageUpToDate: a fresh build is byte-identical to the committed package
fresh_package="${temp_root}/fresh.kwinscript"
if ! python3 "${build_tool}" --output "${fresh_package}" > /dev/null; then
    report packageUpToDate "the build tool failed"
elif [ ! -f "${committed_package}" ]; then
    report packageUpToDate "'${expected_name}' is missing; ${rebuild_hint}"
elif ! cmp -s "${fresh_package}" "${committed_package}"; then
    report packageUpToDate "'${expected_name}' is stale, it no longer matches the tree; ${rebuild_hint}"
else
    report packageUpToDate
fi


# reproducibleBuild: building twice gives identical bytes
second_package="${temp_root}/second.kwinscript"
if python3 "${build_tool}" --output "${second_package}" > /dev/null &&
        cmp -s "${fresh_package}" "${second_package}"; then
    report reproducibleBuild
else
    report reproducibleBuild "two builds from the same tree differ"
fi


# packageContents: only the expected entries, and main.js equals the tree's copy
contents_problem=$(python3 - "${repo_path}" "${committed_package}" <<'PYEOF'
import sys
import zipfile
from pathlib import Path

repo, package = Path(sys.argv[1]), Path(sys.argv[2])
if not package.is_file():
    print(f"'{package.name}' is missing")
    sys.exit(0)
contents = sorted(p.relative_to(repo).as_posix() for p in (repo / "contents").rglob("*") if p.is_file())
expected = ["metadata.json"] + contents + ["LICENSE"]
with zipfile.ZipFile(package) as archive:
    names = archive.namelist()
    if names != expected:
        print(f"entries {names}, expected {expected}")
    elif archive.read("contents/code/main.js") != (repo / "contents/code/main.js").read_bytes():
        print("contents/code/main.js in the package differs from the tree")
PYEOF
)
if [ -n "${contents_problem}" ]; then
    report packageContents "${contents_problem}"
else
    report packageContents
fi


# readmeNamesPackage: README.md mentions the current package file name
if grep -q -F -- "${expected_name}" "${repo_path}/README.md"; then
    report readmeNamesPackage
else
    report readmeNamesPackage "README.md does not mention '${expected_name}'"
fi


if [ "${failures}" -gt 0 ]; then
    echo "package_test: ${failures} check(s) failed"
    exit 1
fi
echo "package_test: all checks passed"
exit 0

# End of File #
