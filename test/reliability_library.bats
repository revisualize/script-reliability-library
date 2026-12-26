#!/usr/bin/env bats
#
# Test suite for reliability_library.sh. Run with:  bash test/run_all_tests.sh
# Revision: 7
# Updated:  December 2026
#
# Most tests run a small caller script in a fresh bash process, because the
# library's EXIT trap, exit codes, and refusals only show in a whole script.
# No test writes to the system log: logger is replaced by a stub on PATH.

setup() {
  library_path="${BATS_TEST_DIRNAME}/../reliability_library.sh"
  original_path="${PATH}"
  stub_directory="$(mktemp -d)"
  stub_log="${stub_directory}/logger_calls"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${*}" >> "%s"\n' "${stub_log}" > "${stub_directory}/logger"
  chmod +x "${stub_directory}/logger"
  PATH="${stub_directory}:${PATH}"
  source "${library_path}"
  test_log="$(mktemp)"
  reliability_initialize "test_tool" "${test_log}"
}

teardown() {
  # The logger stub stays on PATH until the library has nothing left to log.
  reliability_run_cleanup || true
  PATH="${original_path}"
  rm -rf -- "${test_log}" "${stub_directory}"
}

@test "log_message writes a timestamped, tool-tagged line and sends the same text to logger" {
  reliability_log_message "hello world"
  run grep -q -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2} test_tool hello world$' "${test_log}"
  [ "${status}" -eq 0 ]
  run grep -q -- "--tag test_tool -- hello world" "${stub_log}"
  [ "${status}" -eq 0 ]
}

@test "require_commands passes when all commands are present" {
  run reliability_require_commands bash sh
  [ "${status}" -eq 0 ]
}

@test "require_commands exits 2 when a command is missing" {
  run reliability_require_commands definitely_not_a_real_command_xyz
  [ "${status}" -eq 2 ]
}

@test "require_commands with no command names exits 2 and says nothing was checked" {
  run reliability_require_commands
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"nothing checked"* ]]
}

@test "create_temporary_directory assigns the path and the directory exists" {
  reliability_create_temporary_directory made_directory
  [ -n "${made_directory}" ]
  [ -d "${made_directory}" ]
}

@test "create_temporary_directory registers the directory for cleanup" {
  reliability_create_temporary_directory made_directory
  [ "${reliability_cleanup_paths[-1]}" = "${made_directory}" ]
}

@test "create_temporary_directory sets a caller variable whose name the old code used for its own locals" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; created_directory=before; reliability_create_temporary_directory created_directory; [ "${created_directory}" != before ] && [ -d "${created_directory}" ] && echo SET' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "SET" ]
}

@test "create_temporary_directory refuses a name with a subscript and runs nothing from it" {
  marker_file="${stub_directory}/subscript_marker"
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory "x[\$(touch ${2})]"' caller "${library_path}" "${marker_file}"
  [ "${status}" -eq 2 ]
  [ ! -e "${marker_file}" ]
  [[ "${output}" == *"refused variable name"* ]]
}

@test "create_temporary_directory refuses an empty name and a name in the library's namespace" {
  run reliability_create_temporary_directory ""
  [ "${status}" -eq 2 ]
  run reliability_create_temporary_directory reliability_anything
  [ "${status}" -eq 2 ]
}

@test "run_cleanup removes registered temporary directories" {
  reliability_create_temporary_directory made_directory
  reliability_run_cleanup
  [ ! -d "${made_directory}" ]
}

@test "a directory cleanup cannot remove is named and turns a successful exit into 1" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory kept_directory; printf "%s\n" "${kept_directory}" > "${2}"; rm() { return 1; }; exit 0' caller "${library_path}" "${stub_directory}/kept_path"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Could not remove temporary directory"* ]]
  rm -rf -- "$(cat "${stub_directory}/kept_path")"
}

@test "a script under set -euo pipefail with no temporary directory exits 0" {
  run bash -c 'set -euo pipefail; source "${1}"; reliability_initialize probe /dev/null; echo done' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "done" ]
}

@test "the script's own exit status is kept under set -e" {
  run bash -c 'set -euo pipefail; source "${1}"; reliability_initialize probe /dev/null; exit 3' caller "${library_path}"
  [ "${status}" -eq 3 ]
}

@test "a caller EXIT trap set before initialize still runs, after cleanup" {
  run bash -c 'trap "echo CALLER_TRAP_RAN" EXIT; source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory work_directory; printf "%s\n" "${work_directory}" > "${2}"' caller "${library_path}" "${stub_directory}/work_path"
  [ "${status}" -eq 0 ]
  [ "${output}" = "CALLER_TRAP_RAN" ]
  [ ! -d "$(cat "${stub_directory}/work_path")" ]
}

@test "the caller EXIT trap sees the script's exit status" {
  run bash -c 'trap "echo \"caller saw \${?}\"" EXIT; source "${1}"; reliability_initialize probe /dev/null; exit 4' caller "${library_path}"
  [ "${status}" -eq 4 ]
  [ "${output}" = "caller saw 4" ]
}

@test "a caller EXIT trap with single quotes in it runs unchanged" {
  run bash -c "trap 'echo \"it'\\''s kept\"' EXIT; source \"\${1}\"; reliability_initialize probe /dev/null" caller "${library_path}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "it's kept" ]
}

@test "initializing twice and sourcing twice run the caller EXIT trap once" {
  run bash -c 'trap "echo ONCE" EXIT; source "${1}"; reliability_initialize probe /dev/null; source "${1}"; reliability_initialize probe /dev/null' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "ONCE" ]
}

@test "sourcing the library again keeps the directories already registered" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory work_directory; source "${1}"; printf "%s\n" "${work_directory}" > "${2}"' caller "${library_path}" "${stub_directory}/second_path"
  [ "${status}" -eq 0 ]
  [ ! -d "$(cat "${stub_directory}/second_path")" ]
}

@test "initializing inside a subshell returns 2 and never runs the parent's EXIT trap twice" {
  run bash -c 'trap "echo PARENT_TRAP" EXIT; source "${1}"; ( reliability_initialize probe /dev/null; echo "subshell initialize returned ${?}" )' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"subshell initialize returned 2"* ]]
  [[ "${output}" == *"called in a subshell; refusing"* ]]
  [ "$(grep -c PARENT_TRAP <<< "${output}")" -eq 1 ]
}

@test "initializing in a subshell after the main shell did is refused and leaves the main shell's directory" {
  run bash -c 'trap "echo CALLER_TRAP" EXIT; source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory work_directory; echo data > "${work_directory}/kept"; ( reliability_initialize probe /dev/null; echo "subshell returned ${?}" ); cat "${work_directory}/kept"' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"subshell returned 2"* ]]
  [[ "${output}" == *data* ]]
  [ "$(grep -c CALLER_TRAP <<< "${output}")" -eq 1 ]
}

@test "a refused initialize leaves the tool name and log file as they were" {
  run bash -c 'source "${1}"; reliability_initialize first_tool /tmp/first.log; ( reliability_initialize second_tool /tmp/second.log; echo "returned ${?} ${reliability_tool_name} ${reliability_log_file}" )' caller "${library_path}"
  [[ "${output}" == *"returned 2 first_tool /tmp/first.log"* ]]
}

@test "initialize without both arguments returns 2 under set -u and changes nothing" {
  run bash -c 'set -u; source "${1}"; reliability_initialize only_one; echo "returned ${?} ${reliability_tool_name}"; trap -p EXIT' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"needs <tool_name> <log_file>"* ]]
  [[ "${output}" == *"returned 2 unnamed_tool"* ]]
  [[ "${output}" != *reliability_handle_exit* ]]
}

@test "a kept caller EXIT trap that sources the library again keeps the script's exit status" {
  run bash -c 'trap "source \"${1}\"; echo TRAP_RAN" EXIT; source "${1}"; reliability_initialize probe /dev/null; exit 4' caller "${library_path}"
  [ "${status}" -eq 4 ]
  [ "${output}" = "TRAP_RAN" ]
}

@test "a kept caller EXIT trap that fails under set -e keeps the script's exit status" {
  run bash -c 'set -euo pipefail; trap "false; echo AFTER_FALSE" EXIT; source "${1}"; reliability_initialize probe /dev/null; exit 4' caller "${library_path}"
  [ "${status}" -eq 4 ]
  [[ "${output}" == *AFTER_FALSE* ]]
  run bash -c 'set -euo pipefail; trap "false" EXIT; source "${1}"; reliability_initialize probe /dev/null; exit 0' caller "${library_path}"
  [ "${status}" -eq 0 ]
}

@test "a kept trap and a cleanup list inherited from the environment are ignored" {
  victim_directory="${stub_directory}/victim"
  mkdir -p "${victim_directory}"
  run env reliability_previous_exit_trap="echo INJECTED" reliability_cleanup_paths="${victim_directory}" reliability_loaded_in_shell=1 bash -c 'source "${1}"; reliability_initialize probe /dev/null; exit 0' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *INJECTED* ]]
  [ -d "${victim_directory}" ]
}

@test "under set -o posix, initialize installs the trap and the directory is removed" {
  run bash -c 'set -o posix; source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory work_directory; printf "%s\n" "${work_directory}" > "${2}"' caller "${library_path}" "${stub_directory}/posix_path"
  [ "${status}" -eq 0 ]
  [ ! -d "$(cat "${stub_directory}/posix_path")" ]
}

@test "under set -o posix, a lock file that cannot be opened exits 2 with the library's message" {
  run bash -c 'set -o posix; source "${1}"; reliability_initialize probe /dev/null; reliability_acquire_lock /nonexistent_directory_for_test/x.lock; echo CONTINUED' caller "${library_path}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Could not open lock file"* ]]
}

@test "run_with_retry returns 0 on immediate success" {
  run reliability_run_with_retry 3 0 true
  [ "${status}" -eq 0 ]
}

@test "run_with_retry succeeds once the command eventually succeeds" {
  attempt_counter_file="$(mktemp)"
  echo 0 > "${attempt_counter_file}"
  flaky_command="$(mktemp)"
  chmod +x "${flaky_command}"
  cat > "${flaky_command}" <<EOF
#!/usr/bin/env bash
attempt_count=\$(cat "${attempt_counter_file}"); attempt_count=\$((attempt_count + 1)); echo "\${attempt_count}" > "${attempt_counter_file}"
[ "\${attempt_count}" -ge 2 ]
EOF
  run reliability_run_with_retry 3 0 "${flaky_command}"
  [ "${status}" -eq 0 ]
  rm -f "${attempt_counter_file}" "${flaky_command}"
}

@test "run_with_retry returns the failure status after exhausting attempts" {
  run reliability_run_with_retry 2 0 false
  [ "${status}" -eq 1 ]
}

@test "run_with_retry with no command returns 2 and says nothing was run" {
  run reliability_run_with_retry 2 0
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"nothing run"* ]]
}

@test "acquire_lock: a second holder exits 2 and says it did not run" {
  lock_file="$(mktemp)"
  ready_file="${stub_directory}/holder_ready"
  ( reliability_acquire_lock "${lock_file}"; : > "${ready_file}"; sleep 2 ) &
  for _ in $(seq 1 100); do [ -e "${ready_file}" ] && break; sleep 0.1; done
  [ -e "${ready_file}" ]
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_acquire_lock "${2}"; echo GOT_LOCK' caller "${library_path}" "${lock_file}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Did not run"*"held by another process"* ]]
  [[ "${output}" != *GOT_LOCK* ]]
  wait
  rm -f "${lock_file}"
}

@test "acquire_lock: a lock file that cannot be opened exits 2 and says so" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_acquire_lock /nonexistent_directory_for_test/x.lock; echo CONTINUED' caller "${library_path}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Could not open lock file"* ]]
  [[ "${output}" != *CONTINUED* ]]
}

@test "acquire_lock: an existing lock file keeps its contents" {
  lock_file="${stub_directory}/kept.lock"
  printf 'previous contents\n' > "${lock_file}"
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_acquire_lock "${2}"; echo LOCKED' caller "${library_path}" "${lock_file}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${lock_file}")" = "previous contents" ]
}

@test "acquire_lock: a symbolic link at the lock path is refused and its target is left alone" {
  target_file="${stub_directory}/other_file"
  printf 'must survive\n' > "${target_file}"
  ln -s "${target_file}" "${stub_directory}/linked.lock"
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_acquire_lock "${2}"; echo CONTINUED' caller "${library_path}" "${stub_directory}/linked.lock"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"symbolic link"* ]]
  [[ "${output}" != *CONTINUED* ]]
  [ "$(cat "${target_file}")" = "must survive" ]
}

@test "acquire_lock: a FIFO at the lock path is refused instead of blocking" {
  mkfifo "${stub_directory}/fifo.lock"
  run timeout 10 bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_acquire_lock "${2}"; echo CONTINUED' caller "${library_path}" "${stub_directory}/fifo.lock"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"not a regular file"* ]]
}

@test "acquire_lock: the lock is free again once the holder exits" {
  lock_file="$(mktemp)"
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_acquire_lock "${2}"; echo FIRST' caller "${library_path}" "${lock_file}"
  [ "${status}" -eq 0 ]
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_acquire_lock "${2}"; echo SECOND' caller "${library_path}" "${lock_file}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "SECOND" ]
  rm -f "${lock_file}"
}

@test "log_message returns 2 and says so when the log file cannot be written" {
  run bash -c 'source "${1}"; reliability_initialize probe /nonexistent_directory_for_test/x.log; reliability_log_message hello; echo "returned ${?}"' caller "${library_path}"
  [[ "${output}" == *"could not write to /nonexistent_directory_for_test/x.log"* ]]
  [[ "${output}" == *"returned 2"* ]]
}

@test "log_message still returns 0 when logger fails, and the line is in the log" {
  failing_directory="${stub_directory}/failing"
  mkdir -p "${failing_directory}"
  printf '#!/bin/sh\nexit 9\n' > "${failing_directory}/logger"
  chmod +x "${failing_directory}/logger"
  run bash -c 'PATH="${3}:${PATH}"; source "${1}"; reliability_initialize probe "${2}"; reliability_log_message hello; echo "returned ${?}"' caller "${library_path}" "${test_log}" "${failing_directory}"
  [ "${output}" = "returned 0" ]
  grep -q "probe hello" "${test_log}"
}

@test "log_message returns 2 and writes nothing when date gives no timestamp" {
  run bash -c 'source "${1}"; reliability_initialize probe "${2}"; date() { return 6; }; reliability_log_message hello; echo "returned ${?}"' caller "${library_path}" "${test_log}"
  [[ "${output}" == *"gave no timestamp"* ]]
  [[ "${output}" == *"returned 2"* ]]
  [ ! -s "${test_log}" ]
}

@test "log_message writes a message with line breaks as one line" {
  reliability_log_message "$(printf 'first\nsecond')"
  [ "$(wc -l < "${test_log}")" -eq 1 ]
  grep -q 'test_tool first\\nsecond$' "${test_log}"
}

@test "require_commands exits 2 with the list under set -e even when the log file cannot be written" {
  run bash -c 'set -euo pipefail; source "${1}"; reliability_initialize probe /nonexistent_directory_for_test/x.log; reliability_require_commands definitely_not_a_real_command_xyz; echo CONTINUED' caller "${library_path}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Missing required commands: definitely_not_a_real_command_xyz"* ]]
  [[ "${output}" != *CONTINUED* ]]
}

@test "require_commands lists every missing command, one that starts with a dash included" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; IFS=; reliability_require_commands -p first_missing_xyz bash second_missing_xyz' caller "${library_path}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Missing required commands: -p first_missing_xyz second_missing_xyz"* ]]
}

@test "create_temporary_directory refuses a read-only variable and a name reference and makes no directory" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; readonly fixed_value=x; reliability_create_temporary_directory fixed_value; echo "read-only returned ${?}"; declare -n pointer=reliability_tool_name; reliability_create_temporary_directory pointer; echo "reference returned ${?} ${reliability_tool_name} ${#reliability_cleanup_paths[@]}"' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"read-only returned 2"* ]]
  [[ "${output}" == *"reference returned 2 probe 0"* ]]
}

@test "create_temporary_directory refuses a shell variable that would not keep the path" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory SECONDS; echo "returned ${?} ${#reliability_cleanup_paths[@]}"' caller "${library_path}"
  [[ "${output}" == *"returned 2 0"* ]]
}

@test "create_temporary_directory returns 2 with a message when mktemp fails" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; TMPDIR=/nonexistent_directory_for_test reliability_create_temporary_directory made_directory; echo "returned ${?} [${made_directory:-unset}] ${#reliability_cleanup_paths[@]}"' caller "${library_path}"
  [[ "${output}" == *"mktemp could not create a temporary directory"* ]]
  [[ "${output}" == *"returned 2 [unset] 0"* ]]
}

@test "create_temporary_directory stores a full path when TMPDIR is relative, and cleanup removes it after a cd" {
  mkdir -p "${stub_directory}/relative/scratch"
  run bash -c 'cd "${2}"; source "${1}"; reliability_initialize probe /dev/null; TMPDIR=scratch reliability_create_temporary_directory made_directory; echo "${made_directory}"; cd /' caller "${library_path}" "${stub_directory}/relative"
  [ "${status}" -eq 0 ]
  [[ "${output}" == /* ]]
  [ -z "$(ls -A "${stub_directory}/relative/scratch")" ]
}

@test "a directory cleanup removed is not removed again when something new is made at its path" {
  reliability_create_temporary_directory made_directory
  reliability_run_cleanup
  mkdir "${made_directory}"
  printf 'new contents\n' > "${made_directory}/keep"
  reliability_run_cleanup
  [ -f "${made_directory}/keep" ]
  [ "${#reliability_cleanup_paths[@]}" -eq 0 ]
  rm -rf -- "${made_directory}"
}

@test "acquire_lock: a second lock in the same script exits 2 and says the script already holds one" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_acquire_lock "${2}/first.lock"; reliability_acquire_lock "${2}/second.lock"; echo CONTINUED' caller "${library_path}" "${stub_directory}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"already holds a lock"* ]]
  [[ "${output}" != *CONTINUED* ]]
}

@test "run_with_retry returns the command's own status, under set -e and with a log it cannot write" {
  run reliability_run_with_retry 2 0 bash -c 'exit 7'
  [ "${status}" -eq 7 ]
  run bash -c 'set -euo pipefail; source "${1}"; reliability_initialize probe /nonexistent_directory_for_test/x.log; reliability_run_with_retry 1 0 bash -c "exit 7"' caller "${library_path}"
  [ "${status}" -eq 7 ]
}

@test "run_with_retry returns 2 and makes no further attempt when the delay fails" {
  attempt_log="${stub_directory}/attempts"
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; sleep() { return 7; }; reliability_run_with_retry 3 0 bash -c "echo attempt >> \"${2}\"; exit 1"; echo "returned ${?}"' caller "${library_path}" "${attempt_log}"
  [[ "${output}" == *"delay after attempt 1 of 3 failed"* ]]
  [[ "${output}" == *"returned 2"* ]]
  [ "$(wc -l < "${attempt_log}")" -eq 1 ]
}

@test "a load marker inherited across exec does not make environment state trusted" {
  victim_directory="${stub_directory}/exec_victim"
  mkdir -p "${victim_directory}"
  printf 'source "%s"; reliability_initialize probe /dev/null; echo LOADED; exit 0\n' "${library_path}" > "${stub_directory}/exec_target"
  run env reliability_previous_exit_trap="echo INJECTED" reliability_cleanup_paths="${victim_directory}" bash -c 'export reliability_loaded_in_shell="${$}"; exec bash "${1}"' caller "${stub_directory}/exec_target"
  [ "${status}" -eq 0 ]
  [ "${output}" = "LOADED" ]
  [ -d "${victim_directory}" ]
}

@test "read-only caller variables with plain names do not break the library's functions" {
  run bash -c 'set -euo pipefail; readonly lock_file_path="${2}/plain.lock" message_text=other command_text=other max_attempts=9 cleanup_path=other candidate_command=other; source "${1}"; reliability_initialize probe "${2}/plain.log"; reliability_require_commands bash; reliability_acquire_lock "${lock_file_path}"; reliability_create_temporary_directory work_directory; reliability_run_with_retry 1 0 true; reliability_log_message "disk full"; cat "${2}/plain.log"' caller "${library_path}" "${stub_directory}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"probe disk full" ]]
}

@test "run_with_retry: a caller function sees and sets its own variables, not the library's" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; sleep() { :; }; max_attempts=99; attempt_number=0; calls=0; flaky() { [ "${max_attempts}" = 99 ] || echo WRONG_VALUE; attempt_number=0; calls=$((calls + 1)); [ "${calls}" -lt 9 ] || exit 77; return 5; }; reliability_run_with_retry 3 0 flaky; echo "returned ${?} after ${calls}"' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "returned 5 after 3" ]
}

@test "a caller EXIT trap that calls the library's handler, kept by a second initialize, runs once" {
  run timeout 20 bash -c 'source "${1}"; reliability_initialize probe /dev/null; trap "echo COMBINED; reliability_handle_exit" EXIT; reliability_initialize probe /dev/null; exit 4' caller "${library_path}"
  # 4, not the 0 of the echo that ran just before the trap called the handler.
  [ "${status}" -eq 4 ]
  [ "${output}" = "COMBINED" ]
}

@test "acquire_lock: a flock that fails for another reason exits 2 and reports its status" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; flock() { return 66; }; reliability_acquire_lock "${2}/failing.lock"; echo CONTINUED' caller "${library_path}" "${stub_directory}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"flock exit 66"* ]]
  [[ "${output}" != *CONTINUED* ]]
}

@test "a failed rm counts as a failure even when the shell cannot see the directory" {
  # Moving the directory away stands in for a parent the shell may not search; that needs a user other than root.
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory kept_directory; mv -- "${kept_directory}" "${2}"; rm() { return 1; }; exit 0' caller "${library_path}" "${stub_directory}/moved_directory"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Could not remove temporary directory"* ]]
}

@test "a caller EXIT trap cleared before a second initialize does not run" {
  run bash -c 'source "${1}"; trap "echo CLEARED_TRAP" EXIT; reliability_initialize probe /dev/null; trap - EXIT; reliability_initialize probe /dev/null; reliability_create_temporary_directory work_directory; printf "%s\n" "${work_directory}" > "${2}"; exit 4' caller "${library_path}" "${stub_directory}/cleared_path"
  [ "${status}" -eq 4 ]
  [ -z "${output}" ]
  [ ! -d "$(cat "${stub_directory}/cleared_path")" ]
}

@test "a kept caller EXIT trap that uses return does not hide a failed cleanup or change the status" {
  run bash -c 'source "${1}"; trap "echo KEPT_TRAP_\${?}; return 5; echo AFTER_RETURN" EXIT; reliability_initialize probe /dev/null; reliability_create_temporary_directory kept_directory; rm() { return 1; }; exit 0' caller "${library_path}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Could not remove temporary directory"* ]]
  [[ "${output}" == *KEPT_TRAP_1* ]]
  [[ "${output}" != *AFTER_RETURN* ]]
  rm -rf -- "$(sed -n 's/^Could not remove temporary directory //p' <<< "${output}")"
  run bash -c 'source "${1}"; trap "return 5" EXIT; reliability_initialize probe /dev/null; exit 7' caller "${library_path}"
  [ "${status}" -eq 7 ]
}

@test "log_message writes a tool name with line breaks as one line" {
  reliability_initialize $'two\r\nlines' "${test_log}"
  reliability_log_message "hello"
  [ "$(wc -l < "${test_log}")" -eq 1 ]
  [[ "$(cat "${test_log}")" == *' two\r\nlines hello' ]]
  grep -q -F -- '--tag two\r\nlines -- hello' "${stub_log}"
}

@test "create_temporary_directory refuses every attribute but export and makes no directory" {
  for attribute in a A i l u; do
    run bash -c 'source "${1}"; reliability_initialize probe /dev/null; mktemp() { echo MKTEMP_RAN >&2; return 1; }; declare "-${2}" work_directory; case "${2}" in a|A) work_directory[0]=1;; *) work_directory=1;; esac; reliability_create_temporary_directory work_directory' caller "${library_path}" "${attribute}"
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"has attributes (${attribute})"* ]]
    [[ "${output}" != *MKTEMP_RAN* ]]
  done
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; export work_directory=""; reliability_create_temporary_directory work_directory; [ -d "${work_directory}" ]' caller "${library_path}"
  [ "${status}" -eq 0 ]
}

@test "create_temporary_directory leaves the caller's BASH_REMATCH alone" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; [[ disk42 =~ ([a-z]+)([0-9]+) ]]; reliability_create_temporary_directory work_directory; reliability_create_temporary_directory "bad name" 2> /dev/null; echo "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}"' caller "${library_path}"
  [ "${output}" = "disk-42" ]
}

@test "create_temporary_directory: a directory made for a variable that did not keep the path is removed, or stays registered" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory BASH_COMMAND; echo "returned ${?} registered ${#reliability_cleanup_paths[@]}"' caller "${library_path}"
  [[ "${output}" == *"directory removed, nothing registered"* ]]
  [[ "${output}" == *"returned 2 registered 0"* ]]
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; rm() { return 1; }; reliability_create_temporary_directory BASH_COMMAND; echo "returned ${?} registered ${#reliability_cleanup_paths[@]}"; unset -f rm' caller "${library_path}"
  [[ "${output}" == *"cleanup will try again"* ]]
  [[ "${output}" == *"returned 2 registered 1"* ]]
  [ "${status}" -eq 0 ]
}

@test "log_message returns 2 when date succeeds and prints nothing" {
  run bash -c 'source "${1}"; reliability_initialize probe "${2}/empty_date.log"; date() { :; }; reliability_log_message hello; echo "returned ${?}"; [ ! -e "${2}/empty_date.log" ]' caller "${library_path}" "${stub_directory}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"returned 2"* ]]
}

@test "initializing inside a process substitution returns 2" {
  run bash -c 'source "${1}"; reliability_initialize probe /dev/null; reliability_create_temporary_directory work_directory; cat <(reliability_initialize probe /dev/null 2>&1; echo "returned ${?}"); [ -d "${work_directory}" ] && echo STILL_THERE' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"returned 2"* ]]
  [[ "${output}" == *STILL_THERE* ]]
}

@test "initialize with an empty tool name or log file returns 2 and changes nothing" {
  run bash -c 'source "${1}"; reliability_initialize "" /dev/null; echo "first ${?}"; reliability_initialize probe ""; echo "second ${?} ${reliability_tool_name} $(trap -p EXIT)"' caller "${library_path}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"first 2"* ]]
  [[ "${output}" == *"second 2 unnamed_tool "* ]]
  [[ "${output}" != *reliability_handle_exit* ]]
}
