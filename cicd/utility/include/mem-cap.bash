#!/usr/bin/env bash

#  shellcheck disable=2034  ## memCap and the nameref's array are for the caller.

##	Purpose: The memory cap for a cicd run and the containers it starts, so a
##		runaway step dies alone. On 2026-11-08 another project's analyzer
##		container took 67 GB plus 18 GB of swap on b23, and the box's OOM guard
##		killed the desktop session instead. Source this and call:
##			fMemCap             sets memCap from CICD_MEM_CAP, or the default.
##			                    Anything else: one line, and false.
##			fMemCtrArgs ARRAY   fills ARRAY with docker run's flags for the cap:
##			                    no swap, and first in line for the OOM killer.
##			                    Empty under CICD_MEM_CAP=none.
##			fMemScope SCRIPT [ARG...]
##			                    runs SCRIPT again in a systemd user scope at the
##			                    cap, once per run, where one can be had.
##		CICD_MEM_CAP is a docker size such as 24g, or none. The default is a
##		third of the RAM, from 4g to 32g. A step killed at the cap exits 137.
##		No step needs more: the peaks on b23 in the 2 weeks to 2026-11-09 were
##		the C leak checks 12.3 GB (CodeQL), C lint 8.2 GB, Go's fuzzer 1.0 GB
##		and the language tests 0.9 GB, page cache included. So none gets the
##		48g default for a step over 24 GB.
##		SHCLW_SYSTEMD_RUN names another systemd-run, for a test.
##	Copyright © 2026 Jim Collier [ID: 2უNაɘ«҂թȹɤξπ๙¿ձϖ]
##	Licensed under The MIT License (MIT). Full text at:
##		https://mit-license.org/
##	SPDX-License-Identifier: MIT

memCap="${memCap:-}"

## fMemDefault KB: the default cap for KB of RAM. A count that isn't a plain number counts as none.
fMemDefault(){
	local kb="$1" gb
	[[ "${kb}" =~ ^[0-9]{1,15}$ ]] || kb=0
	gb=$((10#${kb} / 3 / 1048576))
	((gb <= 32)) || gb=32
	((gb >= 4)) || gb=4
	echo "${gb}g"
}

## Linux, then macOS and FreeBSD, which give bytes.
fMemTotalKb(){
	local kb="" b=""
	kb="$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo 2>/dev/null || true)"
	if [[ ! "${kb}" =~ ^[0-9]{1,15}$ ]]; then
		b="$(sysctl -n hw.memsize 2>/dev/null || sysctl -n hw.physmem 2>/dev/null || true)"
		kb=0; if [[ "${b}" =~ ^[0-9]{1,18}$ ]]; then kb=$((10#${b} / 1024)); fi
	fi
	echo "${kb}"
}

## Matched, never read as arithmetic, so x[$(cmd)] runs nothing.
fMemCap(){
	local cap="${CICD_MEM_CAP:-}"
	memCap=""
	if [[ -z "${cap}" ]]; then cap="$(fMemDefault "$(fMemTotalKb)")"; fi
	if [[ "${cap}" != none && ! "${cap}" =~ ^[1-9][0-9]{0,14}[kmgKMG]?$ ]]; then
		echo "CICD_MEM_CAP is '${cap}'; want a docker size such as 24g, or none" >&2
		return 1
	fi
	memCap="${cap,,}"
}

fMemCtrArgs(){   ## fMemCtrArgs ARRAY
	local -n out_m7k="$1"
	out_m7k=()
	fMemCap || return 1
	if [[ "${memCap}" != none ]]; then out_m7k=(--memory "${memCap}" --memory-swap "${memCap}" --oom-score-adj 1000); fi
	return 0
}

## A container is dockerd's child, not this scope's, so fMemCtrArgs caps those.
## A box with no user systemd (macOS, FreeBSD, a bare CI runner) runs as before.
## OOMPolicy=continue, so a step the kernel kills fails, and the cleanup still
## runs. Call fMemCap first. SHCLW_MEM_SCOPED is the cap the run is under, or none.
fMemScope(){
	local sdRun="${SHCLW_SYSTEMD_RUN:-systemd-run}"
	[[ -z "${SHCLW_MEM_SCOPED:-}" ]] || return 0
	export SHCLW_MEM_SCOPED=none
	[[ -n "${memCap}" && "${memCap}" != none ]] || return 0
	command -v "${sdRun}" >/dev/null 2>&1 || return 0
	command -v choom >/dev/null 2>&1 || return 0
	"${sdRun}" --user --scope --quiet true >/dev/null 2>&1 || return 0
	SHCLW_MEM_SCOPED="${memCap}"
	exec "${sdRun}" --user --scope --quiet -p "MemoryMax=${memCap^^}" -p MemorySwapMax=0 -p OOMPolicy=continue \
		choom -n 1000 -- bash "$@"
}


##	History:
##		- 2026-11-09 JC: Created.
