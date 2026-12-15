#!/usr/bin/env bats
#
# check_container_runtime()'s boot probe and the /proc/pressure rung (#129):
# the probe boots with the same --kernel-arg psi=1 builds get, and its
# MACKAS-PSI marker line decides the rung. A fake `container` records the
# probe's argv and prints whatever marker the test asks for.
#
# Copyright (C) 2026 Koen Kooi <koen@dominion.thruhere.net>
# SPDX-License-Identifier: GPL-3.0-or-later

load helpers

# Not bats' `run`: sourcing mackas replaces it with mackas's own run().
probe() {
	out="$(check_container_runtime 2>&1)" && rc=0 || rc=$?
}

# Functions, not bare [[ ]] or `! grep`: neither fails a test unless it is
# the last line (bash 3.2 does not errexit on them).
has() { grep -qF -- "$1" <<<"$out"; }
lacks() { if grep -qF -- "$1" <<<"$out"; then return 1; fi; }

setup() {
	MACKAS_LIB_ONLY=1
	export MACKAS_LIB_ONLY
	# shellcheck disable=SC1090
	. "$MACKAS"
	TESTDIR="$(make_tmpdir)"
	export HOME="$TESTDIR"
	setup_colors
	set_defaults
	KAS_IMAGE="ghcr.io/siemens/kas/kas:5.5"
	N_PASS=0; N_WARN=0; N_FAIL=0
	mkdir -p "$TESTDIR/fakebin"
	cat > "$TESTDIR/fakebin/container" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
	--version) echo "container CLI version ${FAKE_CVER:-1.6.1}" ;;
	system) echo "status running" ;;
	image) printf 'NAME TAG\nghcr.io/siemens/kas/kas 5.5\n' ;;
	run)
		printf '%s\n' "$@" > "$FAKE_RUN_LOG"
		[ -n "${FAKE_RUN_OUT:-}" ] && printf '%s\n' "$FAKE_RUN_OUT"
		exit "${FAKE_RUN_RC:-0}"
		;;
esac
exit 0
MOCK
	chmod +x "$TESTDIR/fakebin/container"
	PATH="$TESTDIR/fakebin:$PATH"
	export FAKE_RUN_LOG="$TESTDIR/run.argv"
}

teardown() {
	rm -rf "$TESTDIR"
}

@test "check probe: boots with --kernel-arg psi=1 by default, before the image" {
	FAKE_RUN_OUT="MACKAS-PSI: yes" probe
	[ "$rc" -eq 0 ]
	want=$(printf 'run\n--rm\n--kernel-arg\npsi=1\n%s\n' "$KAS_IMAGE")
	got=$(head -5 "$FAKE_RUN_LOG")
	[ "$got" = "$want" ]
}

@test "check probe: MACKAS_GUEST_PSI=0 boots without --kernel-arg" {
	MACKAS_GUEST_PSI=0
	FAKE_RUN_OUT="MACKAS-PSI: no" probe
	[ "$rc" -eq 0 ]
	grep -qxF "$KAS_IMAGE" "$FAKE_RUN_LOG"
	if grep -qxF -- '--kernel-arg' "$FAKE_RUN_LOG"; then false; fi
}

@test "check probe: a guest with /proc/pressure is a PASS" {
	FAKE_RUN_OUT=$'entrypoint noise\nMACKAS-PSI: yes' probe
	[ "$rc" -eq 0 ]
	has "[PASS] guest has /proc/pressure"
	lacks "no /proc/pressure"
}

@test "check probe: psi=1 but no /proc/pressure is a WARN, not a FAIL" {
	FAKE_RUN_OUT="MACKAS-PSI: no" probe
	[ "$rc" -eq 0 ]
	has "[WARN] guest booted with psi=1 but has no /proc/pressure"
	lacks "[FAIL]"
}

@test "check probe: MACKAS_GUEST_PSI=0 and no /proc/pressure is info only" {
	MACKAS_GUEST_PSI=0
	FAKE_RUN_OUT="MACKAS-PSI: no" probe
	[ "$rc" -eq 0 ]
	has "[info] guest has no /proc/pressure (MACKAS_GUEST_PSI=0)"
	lacks "[WARN]"
}

@test "check probe: a probe with no marker line warns instead of guessing" {
	FAKE_RUN_OUT="" probe
	[ "$rc" -eq 0 ]
	has "[WARN] could not tell whether the guest has /proc/pressure"
}

@test "check probe: a failed boot keeps the existing kernel warning and skips the PSI rung" {
	FAKE_RUN_RC=1 FAKE_RUN_OUT="MACKAS-PSI: yes" probe
	[ "$rc" -eq 0 ]
	has "could not boot a test container"
	lacks "/proc/pressure"
}

@test "check probe: container older than --kernel-arg support is info only, probes without it" {
	FAKE_CVER=1.1.0 FAKE_RUN_OUT="MACKAS-PSI: no" probe
	[ "$rc" -eq 0 ]
	has "[info] guest /proc/pressure off: container 1.1.0 has no --kernel-arg; builds are unaffected"
	lacks "[WARN]"
	# Without the arg the probe's boot still tests the kernel, and the PSI
	# rung (which would misreport a psi=1 boot) is skipped.
	grep -qxF "$KAS_IMAGE" "$FAKE_RUN_LOG"
	if grep -qxF -- '--kernel-arg' "$FAKE_RUN_LOG"; then false; fi
	has "[PASS] container kernel is usable"
	lacks "guest has /proc/pressure"
	lacks "booted with psi=1"
}

@test "check probe: an old container with MACKAS_GUEST_PSI=0 does not warn about --kernel-arg" {
	MACKAS_GUEST_PSI=0
	FAKE_CVER=1.1.0 FAKE_RUN_OUT="MACKAS-PSI: no" probe
	[ "$rc" -eq 0 ]
	has "[PASS] container kernel is usable"
	lacks "has no --kernel-arg"
}
