#!/usr/bin/env bash

# Runs install.sh in an empty environment with stub KDE and D-Bus commands.
# Nothing is installed and the desktop session is not touched: PATH holds only
# a stub folder, HOME is a temp folder and there is no D-Bus session address.
#
# Usage: install_sh_test.sh <repo path>

set -u

repo_path="${1:-}"
if [ -z "${repo_path}" ] || [ ! -f "${repo_path}/install.sh" ]; then
    echo "usage: install_sh_test.sh <repo path>  (no install.sh found in '${repo_path}')" >&2
    exit 2
fi
repo_path=$(cd "${repo_path}" && pwd)

# Real tools that install.sh calls (everything else it uses is a bash builtin)
real_tools=("bash" "grep" "sed" "sleep" "cut")

sandbox_root=$(mktemp -d "${TMPDIR:-/tmp}/install_sh_test.XXXXXX") || exit 2
cleanup() {
    case "${sandbox_root}" in
        */install_sh_test.*) rm -rf "${sandbox_root}" ;;
    esac
}
trap cleanup EXIT

failures=0

# Builds a fresh sandbox for one scenario: stub bin, home, and a copy of the package
make_sandbox() {
    local scenario="$1"
    sandbox="${sandbox_root}/${scenario}"
    bin="${sandbox}/bin"
    home="${sandbox}/home"
    package="${sandbox}/package"
    call_log="${sandbox}/calls.log"
    output_file="${sandbox}/output.txt"
    mkdir -p "${bin}" "${home}" "${package}"
    : > "${call_log}"
    cp "${repo_path}/install.sh" "${repo_path}/metadata.json" "${package}/"
    local tool real_path
    for tool in "${real_tools[@]}"; do
        real_path=$(type -P "${tool}") || { echo "ABORT: real tool '${tool}' not found" >&2; exit 2; }
        ln -s "${real_path}" "${bin}/${tool}"
    done
    # Canned behaviour, changed by each scenario before add_stub
    unload_output=""
    unload_status=0
    install_status=0
    upgrade_status=0
}

# Writes a stub that logs its name and arguments and returns the canned result
add_stub() {
    local name="$1"
    cat > "${bin}/${name}" <<EOF
#!${bin}/bash
printf '%s\n' "${name} \$*" >> '${call_log}'
case "\$*" in
    *unloadScript*) printf '%s\n' '${unload_output}'; exit ${unload_status} ;;
    *--install*) exit ${install_status} ;;
    *--upgrade*) exit ${upgrade_status} ;;
esac
exit 0
EOF
    chmod +x "${bin}/${name}"
}

# Runs install.sh in the sandbox; stdin is /dev/null and a timeout stops any wait
run_install() {
    local kde_version="$1"
    ( cd "${package}" && timeout 10 env -i PATH="${bin}" HOME="${home}" KDE_SESSION_VERSION="${kde_version}" \
        "${bin}/bash" ./install.sh < /dev/null > "${output_file}" 2>&1 )
    status=$?
}

# Line number of the first call log line containing the text, or 0
call_line() {
    local found
    found=$(grep -n -m 1 -F -- "$1" "${call_log}" | cut -d: -f1)
    echo "${found:-0}"
}

output_has() {
    grep -q -F -- "$1" "${output_file}"
}

# Counts output lines that mention unloading; the installer prints exactly one
unload_line_count() {
    grep -c -i "unload" "${output_file}"
}

report() {
    local scenario="$1"
    shift
    if [ "$#" -eq 0 ]; then
        echo "${scenario}: PASS"
    else
        failures=$((failures + 1))
        local joined
        joined=$(printf '%s; ' "$@")
        echo "${scenario}: FAIL (${joined%; })"
        echo "    exit status: ${status}"
        sed 's/^/    output: /' "${output_file}"
        sed 's/^/    call: /' "${call_log}"
    fi
}

unloaded_text="copy of KWin script 'applicationswitcher' was unloaded"
not_loaded_text="KWin script 'applicationswitcher' was not loaded, nothing to unload"
not_unloaded_text="ould not unload KWin script 'applicationswitcher'"
gdbus_unload="gdbus call --session --dest org.kde.KWin --object-path /Scripting --method org.kde.kwin.Scripting.unloadScript applicationswitcher"
qdbus6_unload="qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript applicationswitcher"
unexpected_text="unexpected reply from 'gdbus'"
gdbus_reconfigure="org.kde.KWin.reconfigure"
qdbus6_reconfigure="qdbus6 org.kde.KWin /KWin reconfigure"
any_unload="unloadScript"

# Checks that the named call log lines exist and come in the given order.
# Arguments: pairs of a label and a line number from call_line.
check_order() {
    local previous_label="" previous_line=0
    while [ "$#" -ge 2 ]; do
        if [ "$2" -eq 0 ]; then
            problems+=("no $1 call")
        elif [ "$2" -le "${previous_line}" ]; then
            problems+=("$1 not after ${previous_label}")
        fi
        if [ "$2" -gt 0 ]; then
            previous_label="$1"
            previous_line="$2"
        fi
        shift 2
    done
}


# Sandbox self-check: inside the same env -i environment the KDE and D-Bus
# tools must resolve to the stub folder or to nothing
for stub_set in "all" "none"; do
    make_sandbox "selfCheck_${stub_set}"
    if [ "${stub_set}" = "all" ]; then
        add_stub kpackagetool6
        add_stub gdbus
        add_stub qdbus6
    fi
    for tool in kpackagetool6 gdbus qdbus6; do
        resolved=$(env -i PATH="${bin}" HOME="${home}" "${bin}/bash" -c "command -v ${tool}")
        echo "selfCheck ${stub_set}: ${tool} -> '${resolved}'"
        case "${resolved}" in
            "" | "${bin}/"*) ;;
            *)
                echo "ABORT: '${tool}' resolves outside the stub folder: '${resolved}'" >&2
                exit 2
                ;;
        esac
    done
done


# unloadAfterInstall: KDE 6, gdbus reports the script was unloaded
make_sandbox unloadAfterInstall
unload_output="(true,)"
add_stub kpackagetool6; add_stub kwriteconfig6; add_stub gdbus
run_install 6
problems=()
check_order "kpackagetool6" "$(call_line "kpackagetool6 ")" \
    "kwriteconfig6" "$(call_line "kwriteconfig6 ")" \
    "gdbus unloadScript" "$(call_line "${gdbus_unload}")" \
    "gdbus reconfigure" "$(call_line "${gdbus_reconfigure}")"
output_has "${unloaded_text}" || problems+=("no unloaded line")
[ "$(unload_line_count)" -eq 1 ] || problems+=("not exactly one unload line")
[ "${status}" -eq 0 ] || problems+=("exit status ${status}")
report unloadAfterInstall "${problems[@]}"


# notLoaded: gdbus reports the script was not loaded
make_sandbox notLoaded
unload_output="(false,)"
add_stub kpackagetool6; add_stub kwriteconfig6; add_stub gdbus
run_install 6
problems=()
output_has "${not_loaded_text}" || problems+=("no not-loaded line")
[ "$(unload_line_count)" -eq 1 ] || problems+=("not exactly one unload line")
[ "$(call_line "kpackagetool6 ")" -gt 0 ] || problems+=("no kpackagetool6 call")
[ "${status}" -eq 0 ] || problems+=("exit status ${status}")
report notLoaded "${problems[@]}"


# unloadCallFails: the gdbus unload call exits non-zero
make_sandbox unloadCallFails
unload_output="Error: GDBus.Error:org.freedesktop.DBus.Error.ServiceUnknown"
unload_status=1
add_stub kpackagetool6; add_stub kwriteconfig6; add_stub gdbus
run_install 6
problems=()
output_has "${not_unloaded_text}" || problems+=("no could-not-unload line")
[ "$(unload_line_count)" -eq 1 ] || problems+=("not exactly one unload line")
[ "$(call_line "kpackagetool6 ")" -gt 0 ] || problems+=("no kpackagetool6 call")
[ "${status}" -ne 124 ] || problems+=("timed out, the installer waited")
output_has "[y/N]" && problems+=("installer prompted")
[ "${status}" -eq 0 ] || problems+=("exit status ${status}")
report unloadCallFails "${problems[@]}"


# unexpectedReply: the gdbus unload call succeeds but prints something else
make_sandbox unexpectedReply
unload_output="(something else,)"
add_stub kpackagetool6; add_stub kwriteconfig6; add_stub gdbus
run_install 6
problems=()
output_has "${not_unloaded_text}" || problems+=("no could-not-unload line")
output_has "${unexpected_text}" || problems+=("no unexpected-reply reason")
[ "$(unload_line_count)" -eq 1 ] || problems+=("not exactly one unload line")
[ "$(call_line "${gdbus_reconfigure}")" -gt 0 ] || problems+=("no reconfigure call")
[ "${status}" -eq 0 ] || problems+=("exit status ${status}")
report unexpectedReply "${problems[@]}"


# noDbusUtility: no D-Bus utility at all
make_sandbox noDbusUtility
add_stub kpackagetool6; add_stub kwriteconfig6
run_install 6
problems=()
output_has "${not_unloaded_text}" || problems+=("no could-not-unload line")
[ "$(unload_line_count)" -eq 1 ] || problems+=("not exactly one unload line")
[ "$(call_line "kpackagetool6 ")" -gt 0 ] || problems+=("no kpackagetool6 call")
[ "${status}" -eq 0 ] || problems+=("exit status ${status}")
report noDbusUtility "${problems[@]}"


# fallbackUtility: only qdbus6 is present
make_sandbox fallbackUtility
unload_output="true"
add_stub kpackagetool6; add_stub kwriteconfig6; add_stub qdbus6
run_install 6
problems=()
check_order "kpackagetool6" "$(call_line "kpackagetool6 ")" \
    "kwriteconfig6" "$(call_line "kwriteconfig6 ")" \
    "qdbus6 unloadScript" "$(call_line "${qdbus6_unload}")" \
    "qdbus6 reconfigure" "$(call_line "${qdbus6_reconfigure}")"
output_has "${unloaded_text}" || problems+=("no unloaded line")
[ "$(unload_line_count)" -eq 1 ] || problems+=("not exactly one unload line")
[ "${status}" -eq 0 ] || problems+=("exit status ${status}")
report fallbackUtility "${problems[@]}"


# plasmaFive: KDE 5 path, gdbus reports the script was unloaded
make_sandbox plasmaFive
unload_output="(true,)"
add_stub kpackagetool5; add_stub kwriteconfig5; add_stub gdbus
run_install 5
problems=()
check_order "kpackagetool5" "$(call_line "kpackagetool5 ")" \
    "kwriteconfig5" "$(call_line "kwriteconfig5 ")" \
    "gdbus unloadScript" "$(call_line "${gdbus_unload}")" \
    "gdbus reconfigure" "$(call_line "${gdbus_reconfigure}")"
output_has "${unloaded_text}" || problems+=("no unloaded line")
[ "${status}" -eq 0 ] || problems+=("exit status ${status}")
report plasmaFive "${problems[@]}"


# upgradePath: kpackagetool6 --install fails, --upgrade succeeds
make_sandbox upgradePath
unload_output="(true,)"
install_status=1
add_stub kpackagetool6; add_stub kwriteconfig6; add_stub gdbus
run_install 6
problems=()
check_order "kpackagetool6 --install" "$(call_line "kpackagetool6 --type=KWin/Script --install")" \
    "kpackagetool6 --upgrade" "$(call_line "kpackagetool6 --type=KWin/Script --upgrade")" \
    "kwriteconfig6" "$(call_line "kwriteconfig6 ")" \
    "gdbus unloadScript" "$(call_line "${gdbus_unload}")" \
    "gdbus reconfigure" "$(call_line "${gdbus_reconfigure}")"
[ "${status}" -eq 0 ] || problems+=("exit status ${status}")
report upgradePath "${problems[@]}"


# installFailsNoUnload: both --install and --upgrade fail, so nothing is unloaded
make_sandbox installFailsNoUnload
unload_output="(true,)"
install_status=1
upgrade_status=1
add_stub kpackagetool6; add_stub kwriteconfig6; add_stub gdbus
run_install 6
problems=()
[ "$(call_line "kpackagetool6 --type=KWin/Script --upgrade")" -gt 0 ] || problems+=("no --upgrade call")
[ "$(call_line "${any_unload}")" -eq 0 ] || problems+=("unloadScript was called")
[ "$(call_line "${gdbus_reconfigure}")" -eq 0 ] || problems+=("reconfigure was called")
[ "${status}" -ne 0 ] || problems+=("exit status 0")
report installFailsNoUnload "${problems[@]}"


# packageToolMissing: no kpackagetool6 at all, so nothing is unloaded
make_sandbox packageToolMissing
unload_output="(true,)"
add_stub kwriteconfig6; add_stub gdbus
run_install 6
problems=()
[ "$(call_line "${any_unload}")" -eq 0 ] || problems+=("unloadScript was called")
[ "${status}" -ne 0 ] || problems+=("exit status 0")
report packageToolMissing "${problems[@]}"


if [ "${failures}" -gt 0 ]; then
    echo "install_sh_test: ${failures} scenario(s) failed"
    exit 1
fi
echo "install_sh_test: all scenarios passed"
exit 0

# End of File #
