# shellcheck shell=bash
# Shared helpers of the sched_ext scheduler units (ported from octarine-os). Sourced, never
# run. Root units use it, so it only ever reads root-owned files: the registry
# (/usr/share/dakota-layers/schedulers.d/<instance>.conf, generated at image build from
# schedulers.tsv), the kernel's sysfs and /var/lib/dakota-layers. No user-writable file and no
# user environment is read here.
#
# Instance names are attacker-chosen (systemd passes whatever follows `scx@`):
# scx_find_instance matches the name EXACTLY against the registry files it finds (it never
# builds a path from the name) and only then returns the registry file.
#
# The paths can be moved with DAKOTA_SCX_* variables for the tests; systemd units run with a
# clean environment, so nothing of the kind is set in production.

# Locations (overridable for the tests) and limits.
SCX_REGISTRY=${DAKOTA_SCX_REGISTRY:-/usr/share/dakota-layers/schedulers.d}
SCX_SYSFS=${DAKOTA_SCX_SYSFS:-/sys/kernel/sched_ext}
SCX_BTF=${DAKOTA_SCX_BTF:-/sys/kernel/btf/vmlinux}
SCX_STATE=${DAKOTA_SCX_STATE:-/var/lib/dakota-layers}
SCX_RUN_DIR=${DAKOTA_SCX_RUN:-/run/dakota-layers}
SCX_MAX_FAILURES=${DAKOTA_SCX_MAX_FAILURES:-3}
SCX_VERIFY_SECONDS=${DAKOTA_SCX_VERIFY_SECONDS:-5}
SCX_IDLE_SECONDS=${DAKOTA_SCX_IDLE_SECONDS:-8}

# scx_log MESSAGE...: log to the journal (logger, tag dakota-scx) and to stderr.
scx_log() {
	logger -t dakota-scx -- "$*" 2>/dev/null || true
	echo "dakota-scx: $*" >&2
}

# scx_kernel: the kernel release (overridable for the tests).
scx_kernel() { echo "${DAKOTA_SCX_KERNEL:-$(uname -r)}"; }

# scx_reg_get <registry file> <KEY>: the value of KEY=value (first match), parsed, never sourced
scx_reg_get() {
	# awk: the first line that starts with "KEY=" prints everything after the "=", then stops.
	awk -v k="$2" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$1"
}

# scx_find_instance <name>: prints the registry file of the exact instance name and returns 0; returns 1 otherwise.
# The name must look like an instance (lower case letters, digits, underscore) AND equal the name of a registry file.
scx_find_instance() {
	local want=${1-} f base
	[[ "${want}" =~ ^[a-z0-9][a-z0-9_]*$ ]] || return 1
	for f in "${SCX_REGISTRY}"/*.conf; do
		[[ -f "${f}" ]] || continue
		# base: the file name without its directory (${f##*/}); compared without ".conf".
		base=${f##*/}
		if [[ "${base%.conf}" == "${want}" ]]; then
			printf '%s\n' "${f}"
			return 0
		fi
	done
	return 1
}

# scx_instances: the instance names of the registry, one per line
scx_instances() {
	local f base
	for f in "${SCX_REGISTRY}"/*.conf; do
		[[ -f "${f}" ]] || continue
		base=${f##*/}
		printf '%s\n' "${base%.conf}"
	done
}

# scx_ops_instance <ops string>: the registered instance a root/ops value belongs to, or nothing. The kernel reports the ops name
# of a loaded scheduler WITH a version suffix (observed: `rusty_1.1.4_x86_64_unknown_linux_gnu`), so an instance matches when the
# string equals its name or starts with `<name>_`; the longest match wins (the registry must have no name that is `<other>_...`:
# a new registry entry that makes that ambiguous needs this matching revisited). An empty or unknown string gives nothing.
scx_ops_instance() {
	local ops=${1-} best="" i
	[[ -n "${ops}" ]] || return 0
	while IFS= read -r i; do
		if [[ "${ops}" == "${i}" || "${ops}" == "${i}_"* ]]; then
			# keep the longest matching name seen so far
			((${#i} > ${#best})) && best=${i}
		fi
	done < <(scx_instances)
	[[ -z "${best}" ]] || printf '%s\n' "${best}"
}

# scx_marker_dir, scx_failure_dir: the state directories of the "disabled for this kernel"
# markers and of the failure counters.
scx_marker_dir() { echo "${SCX_STATE}/scx-disabled"; }
scx_failure_dir() { echo "${SCX_STATE}/scx-failures"; }
