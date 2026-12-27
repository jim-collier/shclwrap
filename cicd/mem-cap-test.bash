#!/usr/bin/env bash

#  shellcheck disable=1090  ## The include's path is worked out at run time.
#  shellcheck disable=1091  ## Not following. The includes are found at run time.
#  shellcheck disable=2016  ## The greps look for literal "${memArgs[@]}" text.

##	Purpose: Test df2tj. A cicd run caps its memory with no swap, so a runaway
##		step dies alone. CICD_MEM_CAP is a docker size or none, and anything
##		else fails in one line before anything starts. Each container gets
##		--memory and --memory-swap at the cap and --oom-score-adj 1000, and the
##		run goes in a systemd user scope at the cap, once, where one can be had.
##		Runs copies of c-checks.bash, lang-checks.bash and cicd.bash in a
##		stand-in tree, with a fake docker and systemd-run on PATH.
##	Copyright © 2026 Jim Collier [ID: 2უNაɘ«҂թȹɤξπ๙¿ձϖ]
##	SPDX-License-Identifier: MIT

set -Eeuo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "${here}/.." && pwd)"
lib="${here}/utility/include/mem-cap.bash"
fails=0
fFail(){ echo "df2tj: $*" >&2; fails=$((fails + 1)); }
[[ -f "${lib}" ]] || { echo "df2tj: no ${lib}" >&2; exit 1; }
source "${here}/utility/include/safe-rm.bash"
source "${lib}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/test_shclw_memcap_XXXXXX")"
touch "${scratch}/.shclw-memcap-owned"
fCleanup(){
	if [[ -f "${scratch}/.shclw-memcap-owned" ]]; then fSafeRm "${scratch}" >/dev/null; fi
	return 0
}
trap fCleanup EXIT
probe="${scratch}/probe"

## The default: a third of the RAM, from 4g to 32g. fWantDefault KB WANT
fWantDefault(){ local got; got="$(fMemDefault "$1")"; [[ "${got}" == "$2" ]] || fFail "fMemDefault '$1' gave '${got}', want '$2'"; return 0; }
fWantDefault 131072000 32g
fWantDefault 100663296 32g
fWantDefault 50331648  16g
fWantDefault 12582912  4g
fWantDefault 4194304   4g
fWantDefault 0         4g
fWantDefault ""        4g
fWantDefault "x[\$(touch ${probe})]" 4g

## fWantArgs VALUE WANT: the container flags for CICD_MEM_CAP=VALUE, or "fail".
fWantArgs(){
	local got rc=0 err
	local -a a=()
	err="$(CICD_MEM_CAP="$1" fMemCtrArgs a 2>&1)" || rc=$?
	CICD_MEM_CAP="$1" fMemCtrArgs a 2>/dev/null || true
	got="${a[*]}"
	if [[ "$2" == fail ]]; then
		((rc)) || fFail "CICD_MEM_CAP='$1' was taken, as '${got}'"
		[[ -z "${got}" ]] || fFail "CICD_MEM_CAP='$1' failed but left flags: ${got}"
		[[ "$(wc -l <<<"${err}")" == 1 && "${err}" == "CICD_MEM_CAP is '$1'; want a docker size such as 24g, or none" ]] \
			|| fFail "CICD_MEM_CAP='$1' didn't fail in one line: ${err}"
	else
		((rc == 0)) || fFail "CICD_MEM_CAP='$1' failed: ${err}"
		[[ "${got}" == "$2" ]] || fFail "CICD_MEM_CAP='$1' gave '${got}', want '$2'"
	fi
	return 0
}
default="$(fMemDefault "$(fMemTotalKb)")"
fWantArgs ""    "--memory ${default} --memory-swap ${default} --oom-score-adj 1000"
fWantArgs 7g    "--memory 7g --memory-swap 7g --oom-score-adj 1000"
fWantArgs 7G    "--memory 7g --memory-swap 7g --oom-score-adj 1000"
fWantArgs 512m  "--memory 512m --memory-swap 512m --oom-score-adj 1000"
fWantArgs none  ""
for bad in lots 0 07g 7gb 7t -1g " 7g" "7g " "none " NONE "1+1" "x[\$(touch ${probe})]"; do fWantArgs "${bad}" fail; done
## A cap string is never evaluated, so it can't run anything.
if [[ -e "${probe}" ]]; then fFail "a cap string ran a command"; fi

## Stand-ins: docker logs and starts nothing; systemd-run logs, answers the
## probe by SD_PROBE (ok or fail), and runs what follows "--", choom left out.
mkdir -p "${scratch}/bin"
cat > "${scratch}/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${DOCKER_LOG}"
[[ "${DOCKER_SHIM:-ok}" != down ]] || exit 1
case "$1" in
	run) echo "ran in a container" ;;
	image) if [[ "$2" == inspect ]]; then echo sha256:0123456789abcdef0123; fi ;;
	container) exit 1 ;;
esac
exit 0
EOF
cat > "${scratch}/bin/systemd-run" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${SD_LOG}"
if [[ "$*" == "--user --scope --quiet true" ]]; then [[ "${SD_PROBE:-ok}" == ok ]]; exit; fi
while (($#)) && [[ "$1" != -- ]]; do shift; done
shift
exec "$@"
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "${scratch}/bin/choom"
chmod +x "${scratch}/bin/docker" "${scratch}/bin/systemd-run" "${scratch}/bin/choom"
scopeLine="--user --scope --quiet -p MemoryMax=7G -p MemorySwapMax=0 -p OOMPolicy=continue choom -n 1000 -- bash"

## fMemScope runs the script again in the scope, once.
cat > "${scratch}/scoped.bash" <<'EOF'
source "$1"
fMemCap || exit 2
fMemScope "${BASH_SOURCE[0]}" "$@"
echo "in scope ${SHCLW_MEM_SCOPED} args $*"
EOF
fScope(){   ## fScope [VAR=VALUE...]: runs scoped.bash, with SD_LOG fresh.
	: > "${scratch}/sd.log"
	env -u SHCLW_MEM_SCOPED -u CICD_MEM_CAP PATH="${scratch}/bin:${PATH}" SD_LOG="${scratch}/sd.log" "$@" \
		bash "${scratch}/scoped.bash" "${lib}" two words 2>&1
}
out="$(fScope CICD_MEM_CAP=7g)"
[[ "${out}" == "in scope 7g args ${lib} two words" ]] || fFail "the scope run said: ${out}"
[[ "$(sed -n 2p "${scratch}/sd.log")" == "${scopeLine} ${scratch}/scoped.bash ${lib} two words" ]] \
	|| fFail "systemd-run got: $(cat "${scratch}/sd.log")"
[[ "$(wc -l <"${scratch}/sd.log")" == 2 ]] || fFail "systemd-run ran $(wc -l <"${scratch}/sd.log") times, want the probe and the run once"
out="$(fScope CICD_MEM_CAP=7g SD_PROBE=fail)"
[[ "${out}" == "in scope none args ${lib} two words" ]] || fFail "with no user systemd it said: ${out}"
out="$(fScope CICD_MEM_CAP=none)"
[[ "${out}" == "in scope none args ${lib} two words" && ! -s "${scratch}/sd.log" ]] || fFail "CICD_MEM_CAP=none still made a scope: ${out}"
out="$(fScope CICD_MEM_CAP=7g SHCLW_MEM_SCOPED=7g)"
[[ "${out}" == "in scope 7g args ${lib} two words" && ! -s "${scratch}/sd.log" ]] || fFail "a run already in its scope made another: ${out}"

## A stand-in tree with the real entry scripts and includes.
tree="${scratch}/tree"
mkdir -p "${tree}/cicd" "${tree}/source/c" "${tree}/source/python" "${tree}/source/rust" "${scratch}/work" "${scratch}/host-temp"
cp "${here}"/*.bash "${here}"/*.py "${here}/tool-pins.env" "${tree}/cicd/"
cp -r "${here}/utility" "${tree}/cicd/"
cp "${root}/source/c/shcl-pins.env" "${tree}/source/c/"
cp "${root}/source/python/shcl-pins.env" "${tree}/source/python/"
cp "${root}/source/rust/rust-toolchain.toml" "${tree}/source/rust/"
printf 'echo "ran on the host"\n' > "${tree}/cicd/c-in-container.bash"
printf 'echo "ran on the host"\n' > "${tree}/cicd/lang-in-container.bash"

## fEntry SCRIPT VALUE [VAR=VALUE...]: runs SCRIPT's quick-like mode with CICD_MEM_CAP=VALUE.
fEntry(){
	local script="$1" value="$2" rc=0; shift 2
	local -a args=(quick 3 "${scratch}/work"); [[ "${script}" == c-checks.bash ]] || args=(test "${scratch}/work")
	: > "${scratch}/docker.log"; : > "${scratch}/sd.log"
	env -u SHCLW_CICD_LOCK -u SHCLW_C_HOST -u SHCLW_LANG_HOST -u SHCLW_KEEP_TEMP -u SHCLW_MEM_SCOPED \
		PATH="${scratch}/bin:${PATH}" DOCKER_LOG="${scratch}/docker.log" SD_LOG="${scratch}/sd.log" CICD_MEM_CAP="${value}" "$@" \
		bash "${tree}/cicd/${script}" "${args[@]}" > "${scratch}/out" 2>&1 || rc=$?
	return "${rc}"
}
for script in c-checks.bash lang-checks.bash; do
	fEntry "${script}" "" SD_PROBE=fail || fFail "${script}: the default failed: $(cat "${scratch}/out")"
	[[ "$(grep '^run ' "${scratch}/docker.log")" == *" --memory ${default} --memory-swap ${default} --oom-score-adj 1000 "* ]] \
		|| fFail "${script}: the default container isn't capped: $(grep '^run ' "${scratch}/docker.log")"
	fEntry "${script}" 7g || fFail "${script}: 7g failed: $(cat "${scratch}/out")"
	[[ "$(grep '^run ' "${scratch}/docker.log")" == *" --memory 7g --memory-swap 7g --oom-score-adj 1000 "* ]] \
		|| fFail "${script}: 7g didn't reach the container: $(grep '^run ' "${scratch}/docker.log")"
	## Alone, it runs in its own scope first.
	[[ "$(sed -n 2p "${scratch}/sd.log")" == "${scopeLine} ${tree}/cicd/${script} "* ]] || fFail "${script}: alone, it didn't go in a scope: $(cat "${scratch}/sd.log")"
	fEntry "${script}" none || fFail "${script}: none failed: $(cat "${scratch}/out")"
	grep -q '^run ' "${scratch}/docker.log" || fFail "${script}: none started no container"
	if grep -qE '^run .*(--memory|--oom-score-adj)' "${scratch}/docker.log"; then fFail "${script}: none still capped the container"; fi
	[[ ! -s "${scratch}/sd.log" ]] || fFail "${script}: none still made a scope"
	fEntry "${script}" 24 || fFail "${script}: a size in bytes failed: $(cat "${scratch}/out")"
	rc=0; fEntry "${script}" "24 GB" || rc=$?
	((rc)) || fFail "${script}: '24 GB' was taken"
	[[ "$(cat "${scratch}/out")" == "CICD_MEM_CAP is '24 GB'; want a docker size such as 24g, or none" ]] || fFail "${script}: a bad cap said: $(cat "${scratch}/out")"
	[[ ! -s "${scratch}/docker.log" && ! -s "${scratch}/sd.log" ]] || fFail "${script}: a bad cap still started something: $(cat "${scratch}/docker.log" "${scratch}/sd.log")"
	## The host fallback runs in the scope too.
	fEntry "${script}" 7g DOCKER_SHIM=down || fFail "${script}: the host run failed: $(cat "${scratch}/out")"
	grep -qx 'ran on the host' "${scratch}/out" && [[ "$(sed -n 2p "${scratch}/sd.log")" == "${scopeLine} "* ]] \
		|| fFail "${script}: the host run isn't in a scope: $(cat "${scratch}/out" "${scratch}/sd.log")"
done
## Every container cicd starts carries the flags, from the one helper.
for script in "${here}"/*.bash; do
	[[ "${script##*/}" != mem-cap-test.bash && "${script##*/}" != cpu-cap-test.bash ]] || continue
	runs="$(grep -cE '^[^#]*docker[[:space:]]+(run|create)[[:space:]]' "${script}" || true)"
	((runs)) || continue
	capped="$(grep -cxF $'\t"${memArgs[@]}" \\' "${script}" || true)"
	[[ "${capped}" == "${runs}" ]] || fFail "${script##*/}: ${runs} container start(s), ${capped} with the memory cap"
	grep -qxF 'fMemCtrArgs memArgs || exit 2' "${script}" || fFail "${script##*/}: doesn't take the flags from fMemCtrArgs"
done

## fRun VALUE [VAR=VALUE...]: cicd.bash with every step off, in the stand-in tree.
fRun(){
	local value="$1" rc=0; shift
	: > "${scratch}/docker.log"; : > "${scratch}/sd.log"
	env -u SHCLW_CICD_LOCK -u SHCLW_C_HOST -u SHCLW_LANG_HOST -u SHCLW_KEEP_TEMP -u SHCLW_MEM_SCOPED \
		PATH="${scratch}/bin:${PATH}" DOCKER_LOG="${scratch}/docker.log" DOCKER_SHIM=down SD_LOG="${scratch}/sd.log" \
		HOST_TEMP="${scratch}/host-temp" CICD_MEM_CAP="${value}" "$@" \
		bash "${tree}/cicd/cicd.bash" -y --no-sync --no-format --no-lint --no-tests --no-leakcheck --no-fuzz --no-profile --no-remote \
		> "${scratch}/out" 2>&1 || rc=$?
	return "${rc}"
}
fRun 7g || fFail "cicd.bash at 7g failed: $(cat "${scratch}/out")"
[[ "$(sed -n 2p "${scratch}/sd.log")" == "${scopeLine} ${tree}/cicd/cicd.bash -y --no-sync "* ]] || fFail "cicd.bash didn't go in a scope: $(cat "${scratch}/sd.log")"
[[ "$(grep -c '^\[ shclwrap local CI/CD \]' "${scratch}/out")" == 1 ]] || fFail "cicd.bash didn't run once: $(cat "${scratch}/out")"
grep -qxF 'Memory cap ...: 7g, no swap, the run in a user scope and each container' "${scratch}/out" || fFail "cicd.bash doesn't say it's in its scope: $(cat "${scratch}/out")"
fRun 7g SD_PROBE=fail || fFail "cicd.bash with no user systemd failed: $(cat "${scratch}/out")"
grep -qxF 'Memory cap ...: 7g, no swap, each container (no user scope here)' "${scratch}/out" || fFail "cicd.bash with no user systemd said: $(cat "${scratch}/out")"
logs="$(find "${tree}/cicd/artifacts/lint" -name 'run_*.log' 2>/dev/null | wc -l)"
rc=0; fRun lots || rc=$?
[[ "${rc}" == 2 && "$(cat "${scratch}/out")" == "CICD_MEM_CAP is 'lots'; want a docker size such as 24g, or none" ]] || fFail "cicd.bash took a bad cap (rc ${rc}): $(cat "${scratch}/out")"
[[ ! -s "${scratch}/sd.log" ]] || fFail "cicd.bash made a scope for a bad cap"
[[ "$(find "${tree}/cicd/artifacts/lint" -name 'run_*.log' 2>/dev/null | wc -l)" == "${logs}" ]] || fFail "cicd.bash with a bad cap made a run log"
plan="$(env -u SHCLW_MEM_SCOPED CICD_MEM_CAP=none bash "${here}/cicd.bash" --dry-run)"
[[ "${plan}" == *"Memory cap ...: none (CICD_MEM_CAP=none)"* ]] || fFail "the dry run doesn't show CICD_MEM_CAP=none"

if ((fails)); then echo "df2tj: ${fails} failure(s)" >&2; exit 1; fi
echo "PASS df2tj memory cap with no swap on the run and each container"


##	History:
##		- 2026-11-09 JC: Created.
