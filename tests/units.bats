#!/usr/bin/env bats
#
# Unit tests for mackas' pure helper functions, exercised in isolation by
# sourcing the script with MACKAS_LIB_ONLY=1 (which suppresses main).
#
# Copyright (C) 2026 Koen Kooi <koen@dominion.thruhere.net>
# SPDX-License-Identifier: GPL-3.0-or-later

load helpers

setup() {
	MACKAS_LIB_ONLY=1
	export MACKAS_LIB_ONLY
	# shellcheck disable=SC1090
	. "$MACKAS"
	TESTDIR="$(make_tmpdir)"
}

teardown() {
	rm -rf "$TESTDIR"
}

# ---------------------------------------------------------------------------
# size_to_gb -- parses the volume-size / memory strings
# ---------------------------------------------------------------------------

@test "size_to_gb: plain gigabytes, several spellings" {
	[ "$(size_to_gb 200G)" = "200" ]
	[ "$(size_to_gb 200g)" = "200" ]
	[ "$(size_to_gb 200GB)" = "200" ]
	[ "$(size_to_gb 200GiB)" = "200" ]
}

@test "size_to_gb: a bare number is treated as gigabytes" {
	[ "$(size_to_gb 42)" = "42" ]
}

@test "size_to_gb: terabytes are scaled by 1024" {
	[ "$(size_to_gb 2T)" = "2048" ]
	[ "$(size_to_gb 1tb)" = "1024" ]
}

@test "size_to_gb: megabytes round UP to whole gigabytes" {
	# 1024M is exactly 1G; anything above must not round down to 1.
	[ "$(size_to_gb 1024M)" = "1" ]
	[ "$(size_to_gb 1025M)" = "2" ]
	[ "$(size_to_gb 1M)" = "1" ]
}

@test "size_to_gb: a non-numeric string yields 0 rather than erroring" {
	[ "$(size_to_gb "")" = "0" ]
	[ "$(size_to_gb "abc")" = "0" ]
}

@test "size_to_gb: real 'du -h' output with a decimal point still parses (near-cap depends on it)" {
	# status_volume() feeds size_to_gb() real `du -h` output like "8.0M" --
	# the decimal point means the unit match below fails (".0m" is not "m"),
	# same as any other unrecognised-unit input, so it falls to the
	# catch-all. That fallback deliberately still reads as GiB, not 0: it
	# overestimates whatever slips through, which errs on the side of a
	# near-cap warning firing rather than a full volume going unreported.
	[ "$(size_to_gb "8.0M")" = "8" ]
}

@test "size_to_gb: the real default volume size parses to 200" {
	[ "$(size_to_gb 200G)" = "200" ]
}

# ---------------------------------------------------------------------------
# valid_size_shape -- the single shape validate_settings()/validate_setup_size()
# both pin MACKAS_VOLUME_SIZE_*/--tmpdir-size et al to.
# ---------------------------------------------------------------------------

@test "valid_size_shape: accepts every unit size_to_gb/size_to_bytes parse" {
	for v in 1T 200G 512M 42 1t 200g 512m 1TB 1TiB 200GB 200GiB 512MB 512MiB; do
		valid_size_shape "$v" || { echo "expected '$v' to be valid" >&2; return 1; }
	done
}

@test "valid_size_shape: refuses an unrecognised unit, garbage or empty" {
	for v in 512K lol "" abc "1t2" "1 T"; do
		! valid_size_shape "$v" || { echo "expected '$v' to be refused" >&2; return 1; }
	done
}

# ---------------------------------------------------------------------------
# nearest_existing_dir -- underpins the writability check
# ---------------------------------------------------------------------------

@test "nearest_existing_dir: an existing directory is returned as-is" {
	[ "$(nearest_existing_dir "$TESTDIR")" = "$TESTDIR" ]
}

@test "nearest_existing_dir: walks up to the nearest existing parent" {
	# Regression guard: writability must be tested against the nearest
	# existing parent, NOT the mount point.
	[ "$(nearest_existing_dir "$TESTDIR/a/b/c/d")" = "$TESTDIR" ]
}

@test "nearest_existing_dir: copes with a path containing spaces" {
	mkdir -p "$TESTDIR/My Build Disk"
	got="$(nearest_existing_dir "$TESTDIR/My Build Disk/oe/work")"
	[ "$got" = "$TESTDIR/My Build Disk" ]
}

@test "nearest_existing_dir: a wholly nonexistent path bottoms out at /" {
	[ "$(nearest_existing_dir "/nonexistent-xyzzy/a/b")" = "/" ]
}

# ---------------------------------------------------------------------------
# volume_mount_point
# ---------------------------------------------------------------------------

@test "volume_mount_point: resolves to a real mount point for /tmp" {
	got="$(volume_mount_point /tmp)"
	[ -n "$got" ]
	[ -d "$got" ]
}

@test "volume_mount_point: works for a path that does not exist yet" {
	got="$(volume_mount_point "$TESTDIR/not/created/yet")"
	[ -n "$got" ]
	[ -d "$got" ]
}

# ---------------------------------------------------------------------------
# adopt_check_ownership -- the noowners fast path must survive a mount point
# with a space in it (a Finder-named external drive, e.g. "1TB WD Blue").
# `df`/`mount`/`find` are overridden as one-line seams for the duration of a
# single test, the same pattern workspace_attach.bats uses for path_device --
# real df/mount output is reproduced verbatim, never reparsed loosely.
# ---------------------------------------------------------------------------

@test "adopt_check_ownership: a mount point containing a space is matched, not truncated" {
	mkdir -p "$TESTDIR/root/work"
	FIND_LOG="$TESTDIR/find.log"
	df() {
		printf 'Filesystem 512-blocks Used Available Capacity Mounted on\n'
		printf '/dev/disk15s1 1953115488 7104 1952703784 1%% /Volumes/1TB WD Blue\n'
	}
	mount() {
		printf '/dev/disk15s1 on /Volumes/1TB WD Blue (apfs, local, noowners)\n'
	}
	find() { printf 'called\n' >>"$FIND_LOG"; command find "$@"; }

	local out rc
	set +e; out="$(adopt_check_ownership "$TESTDIR/root" 2>&1)"; rc=$?; set -e

	[ "$rc" -eq 0 ]
	# The fast path must return before ever walking work/ -- that walk over a
	# real multi-GB OE checkout is the multi-minute stall this function
	# exists to avoid. If $NF truncated the mount point to "Blue", the
	# `mount` grep below would never match and this test would still see
	# 'find' invoked (harmlessly, since work/ is empty here) instead of
	# short-circuiting.
	[ ! -e "$FIND_LOG" ]
	[ -z "$out" ]
}

# ---------------------------------------------------------------------------
# is_setting_name -- guards --set
# ---------------------------------------------------------------------------

# NOTE: bats' own `run` helper must not be used in this file. mackas defines
# a run() of its own (the verbose/dry-run command wrapper), and sourcing the
# script shadows bats' version. These call the functions directly instead.

@test "is_setting_name: accepts real settings and rejects invented ones" {
	is_setting_name MACKAS_VOLUME_SIZE_TMP
	is_setting_name KAS_IMAGE
	! is_setting_name TOTALLY_MADE_UP
}

@test "is_setting_name: does not match on a prefix" {
	! is_setting_name MACKAS_VOLUME
}

# ---------------------------------------------------------------------------
# Defaults and derivation, called directly
# ---------------------------------------------------------------------------

@test "set_defaults leaves cpus and memory sane for this host" {
	set_defaults
	[ "$MACKAS_CPUS" -ge 2 ]
	printf '%s' "$MACKAS_MEMORY" | grep -qE '^[0-9]+g$'
}

@test "set_defaults never asks for more RAM than the host has" {
	set_defaults
	host="$(host_mem_gb)"
	want="$(size_to_gb "$MACKAS_MEMORY")"
	[ "$want" -le "$host" ]
}

@test "derive_paths derives the NFS mount from MACKAS_ROOT when unset" {
	set_defaults
	MACKAS_ROOT="/tmp/mackas-unit"
	MACKAS_NFS_MOUNT=""
	MACKAS_SHORT_LINK="/nonexistent-short-link-xyzzy"
	derive_paths
	[ "$MACKAS_NFS_MOUNT" = "/tmp/mackas-unit/nfs" ]
}

@test "derive_paths falls back to MACKAS_ROOT when the short link is absent" {
	set_defaults
	MACKAS_ROOT="/tmp/mackas-unit"
	MACKAS_SHORT_LINK="/nonexistent-short-link-xyzzy"
	derive_paths
	[ "$MACKAS_BASE" = "/tmp/mackas-unit" ]
	[ "$MACKAS_WORK" = "/tmp/mackas-unit/work" ]
}

@test "derive_paths strips a trailing slash from MACKAS_ROOT (no doubled // in derived paths)" {
	# A user-typed or tab-completed root ("...Angstrom/") must not double up
	# in every "$MACKAS_ROOT/bin"-style concatenation below.
	set_defaults
	MACKAS_ROOT="/tmp/mackas-unit/"
	MACKAS_SHORT_LINK="/nonexistent-short-link-xyzzy"
	derive_paths
	[ "$MACKAS_ROOT" = "/tmp/mackas-unit" ]
	[ "$MACKAS_BASE" = "/tmp/mackas-unit" ]
	[ "$MACKAS_WORK" = "/tmp/mackas-unit/work" ]
}

@test "derive_paths strips multiple trailing slashes from MACKAS_ROOT" {
	set_defaults
	MACKAS_ROOT="/tmp/mackas-unit///"
	MACKAS_SHORT_LINK="/nonexistent-short-link-xyzzy"
	derive_paths
	[ "$MACKAS_ROOT" = "/tmp/mackas-unit" ]
}

@test "derive_paths leaves a bare / as MACKAS_ROOT intact" {
	set_defaults
	MACKAS_ROOT="/"
	MACKAS_SHORT_LINK="/nonexistent-short-link-xyzzy"
	derive_paths
	[ "$MACKAS_ROOT" = "/" ]
}

@test "derive_paths prefers the short link when it RESOLVES to MACKAS_ROOT" {
	# This test used to point MACKAS_SHORT_LINK at a bare directory unrelated
	# to MACKAS_ROOT and assert it was adopted anyway -- it pinned the bug
	# rather than the contract. Merely existing is not the bar; resolving to
	# THIS MACKAS_ROOT is. The stale and dangling cases that "merely exists"
	# let through are covered in volumes.bats.
	set_defaults
	MACKAS_ROOT="$TESTDIR/root"
	mkdir -p "$MACKAS_ROOT"
	MACKAS_SHORT_LINK="$TESTDIR/oe"
	ln -sfn "$MACKAS_ROOT" "$MACKAS_SHORT_LINK"
	derive_paths
	[ "$MACKAS_BASE" = "$MACKAS_SHORT_LINK" ]
	[ "$MACKAS_WORK" = "$MACKAS_SHORT_LINK/work" ]
}

@test "derive_paths does not adopt a short link that resolves elsewhere" {
	set_defaults
	MACKAS_ROOT="$TESTDIR/root"
	mkdir -p "$MACKAS_ROOT" "$TESTDIR/somewhere-else"
	MACKAS_SHORT_LINK="$TESTDIR/oe"
	ln -sfn "$TESTDIR/somewhere-else" "$MACKAS_SHORT_LINK"
	derive_paths
	[ "$MACKAS_BASE" = "$MACKAS_ROOT" ]
}

@test "derive_paths adopts a short link that reaches MACKAS_ROOT through ANOTHER symlink" {
	# same_dir compares fully-resolved paths, not a bare readlink() string --
	# so a link one hop removed (short-link -> alias -> root) must still be
	# adopted, the same as a direct short-link -> root link is.
	set_defaults
	MACKAS_ROOT="$TESTDIR/root"
	mkdir -p "$MACKAS_ROOT"
	ln -sfn "$MACKAS_ROOT" "$TESTDIR/root-alias"
	MACKAS_SHORT_LINK="$TESTDIR/oe"
	ln -sfn "$TESTDIR/root-alias" "$MACKAS_SHORT_LINK"
	derive_paths
	[ "$MACKAS_BASE" = "$MACKAS_SHORT_LINK" ]
	[ "$MACKAS_WORK" = "$MACKAS_SHORT_LINK/work" ]
}

# ---------------------------------------------------------------------------
# kas_env_prefix -- the "paste this back to reproduce it by hand" log header
# ---------------------------------------------------------------------------

@test "kas_env_prefix: includes KAS_CONTAINER_ENGINE, KAS_CONTAINER_IMAGE, and blanks BB_NUMBER_THREADS/PARALLEL_MAKE" {
	# The printed header must reproduce kas_invoke_env() exactly. The thread
	# vars are blanked so a stale shell value cannot pin them (#161).
	set_defaults
	MACKAS_ROOT="$TESTDIR/root"
	MACKAS_SHORT_LINK="/nonexistent-short-link-xyzzy"
	MACKAS_CPUS=6
	derive_paths
	out="$(kas_env_prefix)"
	printf '%s\n' "$out" | grep -qF 'KAS_CONTAINER_ENGINE=docker'
	printf '%s\n' "$out" | grep -qF "KAS_CONTAINER_IMAGE=$KAS_IMAGE"
	printf '%s\n' "$out" | grep -qF 'BB_NUMBER_THREADS= PARALLEL_MAKE= '
	if printf '%s\n' "$out" | grep -qE 'BB_NUMBER_THREADS=[^ ]|PARALLEL_MAKE=[^ ]'; then false; fi
}

@test "kas_env_prefix: still carries the pre-existing PATH/KAS_WORK_DIR/blanked-dirs/GITCONFIG_FILE fields" {
	set_defaults
	MACKAS_ROOT="$TESTDIR/root"
	MACKAS_SHORT_LINK="/nonexistent-short-link-xyzzy"
	derive_paths
	out="$(kas_env_prefix)"
	printf '%s\n' "$out" | grep -qF "PATH=$SHIM_DIR:$BREW_BIN:\$PATH"
	printf '%s\n' "$out" | grep -qF "KAS_WORK_DIR=$MACKAS_WORK"
	printf '%s\n' "$out" | grep -qF 'KAS_BUILD_DIR= DL_DIR= SSTATE_DIR='
	printf '%s\n' "$out" | grep -qF "GITCONFIG_FILE=$MACKAS_GITCONFIG"
}

@test "sourcing with MACKAS_LIB_ONLY=1 does not run a command" {
	# If main had run, setup() would have emitted preflight output or exited.
	# Reaching this point at all is the assertion.
	[ "$MACKAS_LIB_ONLY" = "1" ]
}

# ---------------------------------------------------------------------------
# inspect_holds_volume -- the one matcher volume_in_use and
# restart_container_daemon now share for `container inspect`'s mount-name
# key. Both spacings Apple has actually shipped must match, a name that is
# only a substring elsewhere in the JSON must not, and a name containing ERE
# metacharacters must not false-match some other, similarly-spelled name.
# ---------------------------------------------------------------------------

@test "inspect_holds_volume: matches the historical ' : ' spacing" {
	local detail='{ "mounts" : [ { "name" : "oe-build-tmp" } ] }'
	inspect_holds_volume "$detail" oe-build-tmp
}

@test "inspect_holds_volume: matches a tight ':' spacing too" {
	local detail='{"mounts":[{"name":"oe-build-tmp"}]}'
	inspect_holds_volume "$detail" oe-build-tmp
}

@test "inspect_holds_volume: does not false-match a substring in the image field" {
	# The historical kas-image false positive: a volume named "kas" must not
	# read as held just because it appears inside the image reference.
	local detail='{ "configuration" : { "image" : { "reference" : "ghcr.io/siemens/kas/kas:5.5" } }, "mounts" : [ { "name" : "oe-build-tmp" } ] }'
	assert_fails inspect_holds_volume "$detail" kas
}

@test "inspect_holds_volume: a dot in the name is not a wildcard" {
	# Unescaped, "." in an ERE matches any character, so "a.b" would also
	# match a mount literally named "aXb". It must not.
	local detail='{ "mounts" : [ { "name" : "aXb" } ] }'
	assert_fails inspect_holds_volume "$detail" "a.b"
}

@test "inspect_holds_volume: a name with ERE metacharacters matches only itself" {
	local detail='{ "mounts" : [ { "name" : "vol[1].b" } ] }'
	inspect_holds_volume "$detail" "vol[1].b"
	assert_fails inspect_holds_volume "$detail" "volX1Xb"
}

# ---------------------------------------------------------------------------
# No maintainer-private identifiers ship in the tool.
#
# The tool must be generic: no encoding of one person's disks, host, uid or
# LAN. This greps the shipped files for the specific private strings that were
# purged and fails if any comes back. It is deliberately cheap and blunt --
# a guard, not a style check. The mirror-server files and the Python tests are
# scanned too; this file itself is not, because it necessarily spells out the
# forbidden patterns as literals below.
#
# Note the GPL header's "Koen Kooi <koen@dominion...>" is AUTHORSHIP and stays;
# the patterns below are chosen not to match it.
# ---------------------------------------------------------------------------

@test "guard: no maintainer-private strings remain in the shipped tool" {
	local f pat
	local files="mackas mackas.conf.example README.md docs/architecture.md docs/homebrew.md"
	files="$files mirror-server/mackas-mirrord mirror-server/mackas-mirrord.service"
	files="$files mirror-server/mackas-mirrord.conf.example run-tests.sh"
	files="$files tests/test_mirrord.py"
	# disk names, the private LAN host + its subnet, the taken port + its
	# owner, the uid, and the host-owner literal.
	for pat in \
		'2TB Samsung' \
		'970 EVO' \
		'/Volumes/Foto' \
		'rogue' \
		'172.20.' \
		'iiotool' \
		'8090' \
		'koen:staff'
	do
		for f in $files; do
			if grep -nF "$pat" "$REPO_ROOT/$f"; then
				echo "FORBIDDEN string '$pat' found in $f" >&2
				return 1
			fi
		done
	done
}

@test "guard: the Homebrew PATH prepend has one seam and /opt/homebrew/bin as its only default" {
	# mackas prepends this dir to the PATH of every child it launches, ahead of
	# whatever the caller's own PATH resolved. A second hardcoded copy would
	# reopen the hole tests/hermetic.bats closes by pointing MACKAS_BREW_BIN at
	# the suite's stubs -- and would be invisible from inside a bats file,
	# because it only bites in the child.
	[ "$(grep -cF 'BREW_BIN="${MACKAS_BREW_BIN:-/opt/homebrew/bin}"' "$MACKAS")" -eq 1 ]
	[ "$BREW_BIN" = "$MOCK_BIN" ]   # what helpers.bash sets it to, in-process
	! grep -nE 'PATH=[^#]*/opt/homebrew/bin' "$MACKAS"
}

@test "guard: both generated-file writers quote BREW_BIN, and validate_settings sees it" {
	# The seam is an INPUT, and it reaches two files that are shell code:
	# env.sh (sourced by the user) and the kas-container wrapper (/bin/sh).
	# setup_shim_and_env() shq()d it for the PATH line but pasted it raw into
	# the comment above -- a newline there ends the comment and the rest is
	# code -- and write_kas_wrapper(), which shq()s every other value it bakes
	# in, pasted it raw inside a double-quoted PATH string. Both are the class
	# setup_shim_and_env()'s own comment records as already fixed once.
	#
	# The other three uses are not generated files and need no quoting:
	# kas_env_vars()'s printf argument (display text) and kas_invoke_env()'s
	# two real assignments, in mackas' own shell.
	[ "$(grep -cF 'q_brew="$(shq "$BREW_BIN")"' "$MACKAS")" -eq 2 ]
	# The wrapper must expand its OWN variable at run time, not mackas' value
	# at generation time.
	grep -qF 'exec env PATH="\$SHIM_DIR:\$BREW_BIN:\$PATH"' "$MACKAS"
	# Nothing may interpolate it into a generated comment again.
	[ "$(grep -cF '# $BREW_BIN' "$MACKAS" || true)" -eq 0 ]
	# And it is under validate_settings, so a newline cannot reach either
	# writer in the first place.
	grep -qxF 'BREW_BIN' "$MACKAS"
}

@test "guard: MACKAS_ROOT has no built-in disk-path default in the source" {
	# The default assignment must be empty. A regex catch-all for any
	# 'MACKAS_ROOT="/...' default would have caught the old shipped disk.
	! grep -nE '^\s*MACKAS_ROOT="/.+"' "$MACKAS"
}

# ---------------------------------------------------------------------------
# repo_dir_name_from_url -- the checkout DIRECTORY name 'project add' derives
# from --url, independent of the project's own pin name (a real reported
# confusion: a pin named "Meta-angstrom-wrynose" for the actual repo
# "meta-angstrom" used to leave the checkout ITSELF misnamed to match,
# breaking anything -- kas included -- that expects a checkout's directory
# to be the repo's real name).
# ---------------------------------------------------------------------------

@test "repo_dir_name_from_url: a plain https URL" {
	[ "$(repo_dir_name_from_url https://github.com/angstrom-distribution/meta-angstrom)" = "meta-angstrom" ]
}

@test "repo_dir_name_from_url: the conventional .git suffix is stripped" {
	[ "$(repo_dir_name_from_url https://github.com/angstrom-distribution/meta-angstrom.git)" = "meta-angstrom" ]
}

@test "repo_dir_name_from_url: a trailing slash names nothing extra" {
	[ "$(repo_dir_name_from_url https://github.com/angstrom-distribution/meta-angstrom/)" = "meta-angstrom" ]
}

@test "repo_dir_name_from_url: SCP-style git@host:org/repo.git" {
	[ "$(repo_dir_name_from_url git@github.com:angstrom-distribution/meta-angstrom.git)" = "meta-angstrom" ]
}

@test "repo_dir_name_from_url: the derived name never depends on the project's own pin name" {
	# The whole point: the URL alone decides this, regardless of what the
	# caller happens to be naming the project pin elsewhere.
	[ "$(repo_dir_name_from_url https://github.com/angstrom-distribution/meta-angstrom)" != "Meta-angstrom-wrynose" ]
}

# ---------------------------------------------------------------------------
# checkout_dir_disambiguation_suffix -- #119's three-tier cascade on top of
# repo_dir_name_from_url()'s bare name, so two SIBLING projects pinned under
# the same MACKAS_ROOT that clone the same URL do not derive the identical
# checkout directory name. Real confirmed patterns: a meta-angstrom
# (branch master) and a Meta-angstrom-wrynose (branch wrynose) sharing one
# root, both deriving "meta-angstrom" (tier 2 -- different branch); and
# several independent checkouts of the same repo AND branch, cleaning up
# patches in parallel (tier 3 -- same branch too).
#
# pin_sibling writes the same shape checkout_dir_disambiguation_suffix()
# reads -- projects_dir()/NAME.conf with MACKAS_ROOT/MACKAS_PROJECT_URL/
# MACKAS_PROJECT_BRANCH -- the way cmd_project_add() itself would already
# have left it on disk for an earlier pin under the same root.
# ---------------------------------------------------------------------------

pin_sibling() {
	local name="$1" root="$2" url="$3" branch="$4" dir
	dir="$(projects_dir)"
	mkdir -p "$dir"
	{
		printf 'MACKAS_ROOT=%s\n' "$(shq "$root")"
		printf 'MACKAS_PROJECT_URL=%s\n' "$(shq "$url")"
		printf 'MACKAS_PROJECT_BRANCH=%s\n' "$(shq "$branch")"
	} > "$dir/$name.conf"
}

@test "checkout_dir_disambiguation_suffix: no sibling under this root shares the URL -- empty (tier 1)" {
	HOME="$TESTDIR/home"; export HOME
	[ -z "$(checkout_dir_disambiguation_suffix "$TESTDIR/oe" https://example.com/meta-angstrom main new-pin)" ]
}

@test "checkout_dir_disambiguation_suffix: no siblings pinned at all yet -- empty (tier 1)" {
	# projects_dir() itself does not exist yet -- the very first 'project add'
	# on a fresh Mac. Same defensive '[ -f ] || continue' as
	# pinned_projects_referencing_root() must make this silent, not a glob
	# error.
	HOME="$TESTDIR/home"; export HOME
	[ -z "$(checkout_dir_disambiguation_suffix "$TESTDIR/oe" https://example.com/meta-angstrom main new-pin)" ]
}

@test "checkout_dir_disambiguation_suffix: a sibling under a DIFFERENT root sharing the URL is not counted" {
	HOME="$TESTDIR/home"; export HOME
	pin_sibling other-root-sibling "$TESTDIR/elsewhere" https://example.com/meta-angstrom master
	[ -z "$(checkout_dir_disambiguation_suffix "$TESTDIR/oe" https://example.com/meta-angstrom main new-pin)" ]
}

@test "checkout_dir_disambiguation_suffix: a sibling with a DIFFERENT URL under the same root is not counted" {
	HOME="$TESTDIR/home"; export HOME
	pin_sibling unrelated "$TESTDIR/oe" https://example.com/some-other-repo main
	[ -z "$(checkout_dir_disambiguation_suffix "$TESTDIR/oe" https://example.com/meta-angstrom main new-pin)" ]
}

@test "checkout_dir_disambiguation_suffix: a sibling shares the URL but a different branch -- '-branch' (tier 2)" {
	HOME="$TESTDIR/home"; export HOME
	pin_sibling meta-angstrom "$TESTDIR/oe" https://example.com/meta-angstrom master
	got="$(checkout_dir_disambiguation_suffix "$TESTDIR/oe" https://example.com/meta-angstrom wrynose Meta-angstrom-wrynose)"
	[ "$got" = "-wrynose" ]
}

@test "checkout_dir_disambiguation_suffix: a sibling shares URL AND branch -- '-branch-selfname' (tier 3)" {
	HOME="$TESTDIR/home"; export HOME
	pin_sibling wrynose-a "$TESTDIR/oe" https://example.com/meta-angstrom wrynose
	got="$(checkout_dir_disambiguation_suffix "$TESTDIR/oe" https://example.com/meta-angstrom wrynose wrynose-b)"
	[ "$got" = "-wrynose-wrynose-b" ]
}

@test "checkout_dir_disambiguation_suffix: a tier-2 AND a tier-3 sibling both present -- tier 3 wins" {
	# The most specific match applies regardless of scan order: a
	# different-branch sibling alone would only justify tier 2, but a
	# same-branch sibling ALSO present still collides on '-branch' alone.
	HOME="$TESTDIR/home"; export HOME
	pin_sibling master-copy "$TESTDIR/oe" https://example.com/meta-angstrom master
	pin_sibling wrynose-a "$TESTDIR/oe" https://example.com/meta-angstrom wrynose
	got="$(checkout_dir_disambiguation_suffix "$TESTDIR/oe" https://example.com/meta-angstrom wrynose wrynose-b)"
	[ "$got" = "-wrynose-wrynose-b" ]
}

@test "checkout_dir_disambiguation_suffix: SELF_NAME's own prior pin is excluded from the scan" {
	# cmd_project_add()'s -y overwrite path re-derives this BEFORE its own
	# "config already exists" confirmation, so the name being (re-)pinned is
	# still sitting in projects_dir() from its own earlier run. Left in, it
	# would read as its own sibling (same URL, same branch) and wrongly
	# promote a plain re-run to tier 3.
	HOME="$TESTDIR/home"; export HOME
	pin_sibling demo "$TESTDIR/oe" https://example.com/demo.git main
	[ -z "$(checkout_dir_disambiguation_suffix "$TESTDIR/oe" https://example.com/demo.git main demo)" ]
}

@test "checkout_dir_disambiguation_suffix: a sibling pinned with a trailing .git/slash still matches (tier 2)" {
	# repo_dir_name_from_url() strips a trailing '/' and '.git' before
	# deriving the bare name, so two spellings of the identical URL already
	# collide on the SAME bare directory name -- the comparison here must
	# normalize the same way or it silently misses exactly the case this
	# cascade exists to catch.
	HOME="$TESTDIR/home"; export HOME
	pin_sibling meta-angstrom "$TESTDIR/oe" https://example.com/meta-angstrom.git/ master
	got="$(checkout_dir_disambiguation_suffix "$TESTDIR/oe" https://example.com/meta-angstrom wrynose Meta-angstrom-wrynose)"
	[ "$got" = "-wrynose" ]
}

@test "kas_invoke_env: a stale BB_NUMBER_THREADS/PARALLEL_MAKE in the shell never reaches kas-container (#161)" {
	set_defaults
	MACKAS_ROOT="$TESTDIR/root"
	MACKAS_SHORT_LINK="/nonexistent-short-link-xyzzy"
	derive_paths
	KAS_CONTAINER_REAL="$TESTDIR/fake-kas"
	printf '#!/bin/sh\necho "BBT=[$BB_NUMBER_THREADS] PM=[$PARALLEL_MAKE]"\n' > "$KAS_CONTAINER_REAL"
	chmod +x "$KAS_CONTAINER_REAL"
	out="$(BB_NUMBER_THREADS=18 PARALLEL_MAKE='-j 18' kas_invoke_env "" "$MACKAS_GITCONFIG" build)"
	[ "$out" = "BBT=[] PM=[]" ]
}
