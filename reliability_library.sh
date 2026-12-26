#!/usr/bin/env bash
# ------------------------------------------------------------------------------
#  reliability_library.sh - shared reliability plumbing for shell scripts
#
#  Author:    Joseph Tracy  <https://revisualized.com>
#  Copyright: (c) 2026 Joseph Tracy. All rights reserved.
#  Origin:    Original work by the author, written on the author's own time
#             from public documentation and public references. Contains no
#             proprietary or employer material.
#  License:   All rights reserved, with one permission: you may clone this
#             repository and run its code in a lab of your own, as the
#             project page describes. See LICENSE.
#  Home:      https://revisualized.com
#  Revision:  7
#  Updated:   December 2026
# ------------------------------------------------------------------------------
#
# reliability_library.sh
# Shared reliability plumbing for operational scripts. Source this file;
# do not execute it. Every name it sets is prefixed reliability_, the local
# variables included: a command or function the library runs for the caller
# sees those locals, and a caller's read-only variable of the same name would
# make them fail.
#
# Sourcing contract: call reliability_initialize <tool_name> <log_file>
# before anything else, from the main shell of your script, and call every
# other function from the main shell too. EXIT trap registration happens
# there, once. An EXIT trap your script set before that call is kept and runs
# after the library's cleanup.
#
# Exit and return codes: 0 means the work was done, and 2 means the library
# could not do the job (nothing checked, nothing run, a lock that is held or
# cannot be opened, a log line that could not be written). A run that did
# nothing never reports success. Two codes are not the library's own: a run
# that would have exited 0 exits 1 when a temporary directory could not be
# removed, and run_with_retry returns the command's own status when it gives up.
#

# Everything below needs Bash 4.3 or newer (name references), so an older
# shell stops here with a message instead of failing later in a way that
# looks like success.
if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ] \
    || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 3 ]; }; then
    printf 'reliability_library.sh: needs Bash 4.3 or newer; this is Bash %s. Nothing was loaded.\n' "${BASH_VERSION:-unknown}" >&2
    # shellcheck disable=SC2317  # exit is reached only if the file was run instead of sourced
    return 2 2> /dev/null || exit 2
fi

# Sourcing the file a second time in the same shell keeps the state an
# earlier initialization recorded, so registered directories and a kept caller
# trap are not lost. The state is trusted only when this shell recorded it: a
# variable with one of these names that came from the environment or from a
# parent process is discarded, because the kept trap is run with eval and the
# cleanup list is removed with rm -rf. The marker is the second element of an
# array, because Bash takes only plain strings from the environment, so no
# inherited variable can have one. A process ID would not do: exec keeps it. A
# subshell gets a copy of the array, so a second source there keeps the state.
if [ "${reliability_loaded_in_shell[1]:-}" != "loaded" ]; then
    unset reliability_tool_name reliability_log_file reliability_cleanup_paths \
        reliability_lock_descriptor reliability_previous_exit_trap \
        reliability_ending_exit_status reliability_loaded_in_shell
    reliability_tool_name="unnamed_tool"
    reliability_log_file="/dev/null"
    reliability_cleanup_paths=()
    reliability_lock_descriptor=""
    reliability_previous_exit_trap=""
    reliability_ending_exit_status=""
    reliability_loaded_in_shell=("" "loaded")
fi

reliability_initialize() {
    local reliability_current_exit_trap
    local reliability_trap_prefix="trap -- '"
    local reliability_trap_suffix="' EXIT"
    local reliability_quoted_command
    local reliability_kept_exit_trap=""
    # Every refusal below comes before any state changes, so a refused call
    # leaves the tool name, the log file, and the trap as they were.
    if [ "${#}" -ne 2 ] || [ -z "${1}" ] || [ -z "${2}" ]; then
        printf 'reliability_initialize: needs <tool_name> <log_file>, neither of them empty, and got %s argument(s); nothing changed.\n' "${#}" >&2
        return 2
    fi
    # A subshell inherits the main shell's variables, the cleanup list
    # included, and an EXIT trap set in it runs when the subshell ends. The
    # library's trap there would remove the main shell's directories and run
    # its kept trap early, so every subshell call is refused. The process ID
    # is compared too, because Bash 4.3 leaves BASH_SUBSHELL at 0 in <( ).
    if [ "${BASH_SUBSHELL}" -gt 0 ] || [ "${BASHPID}" != "${$}" ]; then
        printf 'reliability_initialize: called in a subshell; refusing, because an EXIT trap set here would run when the subshell ends and remove the main shell'\''s directories. Call it from the main shell.\n' >&2
        return 2
    fi
    reliability_current_exit_trap="$(trap -p EXIT)"
    # In POSIX mode, Bash 5 prints the default action as "trap -- - EXIT":
    # that means no trap is set.
    if [ "${reliability_current_exit_trap}" = "trap -- - EXIT" ]; then
        reliability_current_exit_trap=""
    fi
    # The library's own trap means this is a repeat call, so the trap kept the
    # first time stays. No trap at all means nothing is kept: one the script
    # has cleared since then must not run.
    if [ "${reliability_current_exit_trap}" = "trap -- 'reliability_handle_exit' EXIT" ]; then
        reliability_kept_exit_trap="${reliability_previous_exit_trap}"
    elif [ -n "${reliability_current_exit_trap}" ]; then
        case "${reliability_current_exit_trap}" in
            "${reliability_trap_prefix}"*"${reliability_trap_suffix}")
                reliability_quoted_command="${reliability_current_exit_trap#"${reliability_trap_prefix}"}"
                reliability_quoted_command="${reliability_quoted_command%"${reliability_trap_suffix}"}"
                # Bash prints a single quote inside the trap command as the four characters '\'';
                # undo that to get the command back exactly as it was set.
                reliability_kept_exit_trap="${reliability_quoted_command//"'\''"/"'"}"
                ;;
            *)
                printf 'reliability_initialize: could not read the existing EXIT trap (%s); refusing to replace it.\n' "${reliability_current_exit_trap}" >&2
                return 2
                ;;
        esac
    fi
    reliability_tool_name="${1}"
    reliability_log_file="${2}"
    reliability_previous_exit_trap="${reliability_kept_exit_trap}"
    trap reliability_handle_exit EXIT
}

# Writes one line to the log file and copies the message to syslog. The log
# file line is the job: when it cannot be written, or GNU date gives no
# timestamp, the function says so and returns 2. The syslog copy is best
# effort: a missing or failing logger does not change the result. Line breaks
# in the message and in the tool name are written as \n and \r, so one call is
# always one line.
reliability_log_message() {
    local reliability_message_text="${1:-}"
    local reliability_logged_tool_name="${reliability_tool_name}"
    local reliability_log_timestamp
    local reliability_escaped_newline='\n'
    local reliability_escaped_return='\r'
    reliability_message_text="${reliability_message_text//$'\r'/"${reliability_escaped_return}"}"
    reliability_message_text="${reliability_message_text//$'\n'/"${reliability_escaped_newline}"}"
    reliability_logged_tool_name="${reliability_logged_tool_name//$'\r'/"${reliability_escaped_return}"}"
    reliability_logged_tool_name="${reliability_logged_tool_name//$'\n'/"${reliability_escaped_newline}"}"
    if ! reliability_log_timestamp="$(date --iso-8601=seconds)" || [ -z "${reliability_log_timestamp}" ]; then
        printf 'reliability_log_message: GNU date gave no timestamp; nothing written to %s.\n' "${reliability_log_file}" >&2
        return 2
    fi
    if ! printf '%s %s %s\n' "${reliability_log_timestamp}" "${reliability_logged_tool_name}" "${reliability_message_text}" \
        >> "${reliability_log_file}"; then
        printf 'reliability_log_message: could not write to %s.\n' "${reliability_log_file}" >&2
        return 2
    fi
    if command -v logger > /dev/null 2>&1; then
        logger --tag "${reliability_logged_tool_name}" -- "${reliability_message_text}" || :
    fi
    return 0
}

reliability_require_commands() {
    local reliability_missing_command_list=()
    local reliability_missing_command_text
    local reliability_candidate_command
    if [ "${#}" -eq 0 ]; then
        reliability_log_message "ERROR: no command names given to reliability_require_commands; nothing checked" || :
        printf 'reliability_require_commands: no command names given; nothing checked\n' >&2
        exit 2
    fi
    for reliability_candidate_command in "${@}"; do
        # "--" keeps a name that starts with a dash from being read as an option.
        if ! command -v -- "${reliability_candidate_command}" > /dev/null 2>&1; then
            reliability_missing_command_list+=("${reliability_candidate_command}")
        fi
    done
    if [ "${#reliability_missing_command_list[@]}" -gt 0 ]; then
        printf -v reliability_missing_command_text '%s ' "${reliability_missing_command_list[@]}"
        reliability_missing_command_text="${reliability_missing_command_text% }"
        reliability_log_message "ERROR: missing required commands: ${reliability_missing_command_text}" || :
        printf 'Missing required commands: %s\n' "${reliability_missing_command_text}" >&2
        exit 2
    fi
}

reliability_acquire_lock() {
    local reliability_lock_file_path="${1:-}"
    local reliability_flock_status=0
    # One lock per script. A second call would open a second descriptor that
    # conflicts with the first one in this same process, and the message would
    # blame another process.
    if [ -n "${reliability_lock_descriptor}" ]; then
        reliability_log_message "ERROR: this script already holds a lock on descriptor ${reliability_lock_descriptor}; refused a second lock on ${reliability_lock_file_path}; did not run." || :
        printf 'Refusing lock path %s: this script already holds a lock on descriptor %s, and the library takes one lock per script; did not run.\n' "${reliability_lock_file_path}" "${reliability_lock_descriptor}" >&2
        exit 2
    fi
    # The lock path must be a regular file or not exist yet. A symbolic link
    # would point the open at another file, and a FIFO would block the open
    # forever, so both are refused when this check runs, and the link check
    # runs again after the open. A path swapped between the two checks can
    # still be followed, so keep lock files in a directory that only the
    # script's own user can write to.
    if [ -L "${reliability_lock_file_path}" ] || { [ -e "${reliability_lock_file_path}" ] && [ ! -f "${reliability_lock_file_path}" ]; }; then
        reliability_log_message "ERROR: lock path ${reliability_lock_file_path} is a symbolic link or not a regular file; did not run." || :
        printf 'Refusing lock path %s: it is a symbolic link or not a regular file; did not run.\n' "${reliability_lock_file_path}" >&2
        exit 2
    fi
    # Let the shell assign a free descriptor instead of hardcoding one and
    # reaching for eval. A fixed number can collide with a descriptor the
    # sourcing script is already using. Requires bash 4.1 or newer.
    # ">>" opens without emptying the file, and "command" keeps a failed
    # redirection from ending the script in POSIX mode, so the failure is
    # reported here instead.
    if ! command exec {reliability_lock_descriptor}>>"${reliability_lock_file_path}"; then
        reliability_log_message "ERROR: could not open lock file ${reliability_lock_file_path}; did not run." || :
        printf 'Could not open lock file %s; did not run.\n' "${reliability_lock_file_path}" >&2
        exit 2
    fi
    if [ -L "${reliability_lock_file_path}" ]; then
        exec {reliability_lock_descriptor}>&-
        reliability_log_message "ERROR: lock path ${reliability_lock_file_path} became a symbolic link while it was opened; did not run." || :
        printf 'Refusing lock path %s: it became a symbolic link while it was opened; did not run.\n' "${reliability_lock_file_path}" >&2
        exit 2
    fi
    flock -n "${reliability_lock_descriptor}" || reliability_flock_status="${?}"
    if [ "${reliability_flock_status}" -eq 1 ]; then
        reliability_log_message "Did not run: ${reliability_lock_file_path} is held by another process." || :
        printf 'Did not run: %s is held by another process.\n' "${reliability_lock_file_path}" >&2
        exit 2
    elif [ "${reliability_flock_status}" -ne 0 ]; then
        reliability_log_message "ERROR: could not lock ${reliability_lock_file_path} (flock exit ${reliability_flock_status}); did not run." || :
        printf 'Could not lock %s (flock exit %s); did not run.\n' "${reliability_lock_file_path}" "${reliability_flock_status}" >&2
        exit 2
    fi
}

reliability_create_temporary_directory() {
    local reliability_destination_name="${1:-}"
    local reliability_created_directory
    local reliability_destination_declaration
    local reliability_destination_attributes
    # The name must be a plain shell variable name outside the library's own
    # reliability_ namespace, so it can never name one of this function's
    # locals and can never carry an array subscript the shell would evaluate.
    # Plain patterns, not =~, which would overwrite the caller's BASH_REMATCH.
    if [ -z "${reliability_destination_name}" ] \
        || [[ "${reliability_destination_name}" == [0123456789]* ]] \
        || [[ "${reliability_destination_name}" == *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_]* ]] \
        || [[ "${reliability_destination_name}" == reliability_* ]]; then
        printf 'reliability_create_temporary_directory: refused variable name %q; use a shell variable name that does not start with reliability_\n' "${reliability_destination_name}" >&2
        return 2
    fi
    # The variable must also hold the path as given. A read-only variable
    # cannot take it, a name reference would pass it on to another variable
    # (this library's own included), and an array, integer, or case-changing
    # attribute would alter it, so any attribute other than export is refused
    # before a directory is made.
    reliability_destination_declaration="$(declare -p "${reliability_destination_name}" 2> /dev/null || :)"
    reliability_destination_attributes="${reliability_destination_declaration#declare -}"
    reliability_destination_attributes="${reliability_destination_attributes%%[[:space:]]*}"
    if [[ "${reliability_destination_declaration}" == "declare -"* ]] \
        && [[ "${reliability_destination_attributes}" == *[!x-]* ]]; then
        printf 'reliability_create_temporary_directory: refused variable %s: it has attributes (%s); use a plain variable\n' "${reliability_destination_name}" "${reliability_destination_attributes}" >&2
        return 2
    fi
    if ! reliability_created_directory="$(mktemp -d)"; then
        printf 'reliability_create_temporary_directory: mktemp could not create a temporary directory; nothing stored in %s\n' "${reliability_destination_name}" >&2
        return 2
    fi
    # A relative TMPDIR gives a relative path, which would name another place
    # once the script changes directory, so the full path is kept instead.
    case "${reliability_created_directory}" in
        /*) ;;
        *) reliability_created_directory="${PWD%/}/${reliability_created_directory}" ;;
    esac
    local -n reliability_destination_reference="${reliability_destination_name}"
    # shellcheck disable=SC2034  # nameref output parameter: this assignment writes to the caller's variable
    reliability_destination_reference="${reliability_created_directory}"
    # A shell variable such as BASH_COMMAND keeps its own value whatever is
    # assigned to it; check that the path is really there before reporting it.
    # A directory that cannot be removed here stays registered for cleanup.
    if [ "${reliability_destination_reference}" != "${reliability_created_directory}" ]; then
        if rm -rf -- "${reliability_created_directory}"; then
            printf 'reliability_create_temporary_directory: variable %s did not keep the path; directory removed, nothing registered\n' "${reliability_destination_name}" >&2
        else
            reliability_cleanup_paths+=("${reliability_created_directory}")
            printf 'reliability_create_temporary_directory: variable %s did not keep the path, and directory %s could not be removed; cleanup will try again\n' "${reliability_destination_name}" "${reliability_created_directory}" >&2
        fi
        return 2
    fi
    reliability_cleanup_paths+=("${reliability_created_directory}")
}

# Removes every registered directory. Returns 0 when each one is gone and 1
# when any could not be removed or rm reported a failure; each of those is named on standard error and
# in the log, never passed over. A directory that was removed leaves the list,
# so a later cleanup never removes something new made at the same path; one
# that could not be removed stays on it.
reliability_run_cleanup() {
    local reliability_cleanup_path
    local reliability_cleanup_status=0
    local reliability_remaining_paths=()
    for reliability_cleanup_path in ${reliability_cleanup_paths[@]+"${reliability_cleanup_paths[@]}"}; do
        if [ -z "${reliability_cleanup_path}" ]; then
            continue
        fi
        # The status of rm counts as well as the path: when the shell may not
        # look inside the parent directory, a path that is still there tests as
        # missing.
        if ! rm -rf -- "${reliability_cleanup_path}" \
            || [ -e "${reliability_cleanup_path}" ] || [ -L "${reliability_cleanup_path}" ]; then
            printf 'Could not remove temporary directory %s\n' "${reliability_cleanup_path}" >&2
            reliability_log_message "ERROR: could not remove temporary directory ${reliability_cleanup_path}" || :
            reliability_remaining_paths+=("${reliability_cleanup_path}")
            reliability_cleanup_status=1
        fi
    done
    reliability_cleanup_paths=(${reliability_remaining_paths[@]+"${reliability_remaining_paths[@]}"})
    return "${reliability_cleanup_status}"
}

reliability_return_status() {
    return "${1}"
}

# Runs the kept trap in a function of its own, so a return in the trap ends
# only the trap and the handler still sets the exit status. It reads two local
# variables of reliability_handle_exit, its only caller. The kept command is
# the caller's own trap text, read back from the shell's own trap -p output.
# It runs almost as it would have without the library: set -e is set aside,
# there are no positional parameters, and a cleanup failure shows in ${?}.
reliability_run_kept_trap() {
    reliability_return_status "${reliability_saved_exit_status}"
    eval "${reliability_trap_to_run}"
}

# The EXIT trap. It saves the exit status first, in a local variable that a
# second source of this file cannot reset, removes the registered
# directories, runs the caller's own EXIT trap (if one was kept) with that
# status in ${?}, and ends with an explicit exit. The kept trap runs to its end
# with set -e set aside, so a failing command in it cannot end the handler
# early and change the status. A kept trap that calls exit itself sets the
# status it names; one that uses return does not change it. A run that would
# have exited 0 exits 1 when a directory could not be removed. One case is out
# of reach: an unset variable under set -u makes Bash end the script inside the
# trap, with the status it was exiting with.
reliability_handle_exit() {
    local reliability_saved_exit_status="${?}"
    local reliability_trap_to_run="${reliability_previous_exit_trap}"
    # A kept trap can call this handler itself. The script is then already
    # ending with a known status, and the last command of the trap must not
    # replace it.
    if [ -n "${reliability_ending_exit_status}" ]; then
        reliability_saved_exit_status="${reliability_ending_exit_status}"
    fi
    # Forget the kept trap before running it: one that calls this handler
    # itself would otherwise start it again without end.
    reliability_previous_exit_trap=""
    if ! reliability_run_cleanup; then
        if [ "${reliability_saved_exit_status}" -eq 0 ]; then
            reliability_saved_exit_status=1
        fi
    fi
    if [ -n "${reliability_trap_to_run}" ]; then
        reliability_ending_exit_status="${reliability_saved_exit_status}"
        reliability_run_kept_trap || :
    fi
    exit "${reliability_saved_exit_status}"
}

reliability_run_with_retry() {
    if [ "${#}" -lt 3 ]; then
        reliability_log_message "ERROR: reliability_run_with_retry needs <max_attempts> <base_delay_seconds> <command...>; nothing run" || :
        printf 'reliability_run_with_retry: needs <max_attempts> <base_delay_seconds> <command...>; nothing run\n' >&2
        return 2
    fi
    local reliability_max_attempts="${1}"
    local reliability_base_delay_seconds="${2}"
    shift 2
    local reliability_attempt_number=1
    local reliability_final_exit_status=0
    local reliability_backoff_delay_seconds
    local reliability_command_text
    printf -v reliability_command_text '%s ' "${@}"
    reliability_command_text="${reliability_command_text% }"
    while true; do
        # Capture the command's own exit status. Using `if "${@}"; then...` here
        # is a trap: an if with a false condition and no else yields ${?} = 0, so
        # the retry would report success after exhausting all attempts.
        "${@}" && return 0
        reliability_final_exit_status=${?}
        if [ "${reliability_attempt_number}" -ge "${reliability_max_attempts}" ]; then
            reliability_log_message "Retry exhausted after ${reliability_max_attempts} attempts: ${reliability_command_text}" || :
            return "${reliability_final_exit_status}"
        fi
        reliability_backoff_delay_seconds=$((reliability_base_delay_seconds * (2 ** (reliability_attempt_number - 1)) + RANDOM % 3))
        reliability_log_message "Attempt ${reliability_attempt_number} failed, retrying in ${reliability_backoff_delay_seconds}s: ${reliability_command_text}" || :
        if ! sleep "${reliability_backoff_delay_seconds}"; then
            reliability_log_message "ERROR: the ${reliability_backoff_delay_seconds}s delay after attempt ${reliability_attempt_number} failed; stopped: ${reliability_command_text}" || :
            printf 'reliability_run_with_retry: the %ss delay after attempt %s of %s failed; stopped without another attempt\n' "${reliability_backoff_delay_seconds}" "${reliability_attempt_number}" "${reliability_max_attempts}" >&2
            return 2
        fi
        reliability_attempt_number=$((reliability_attempt_number + 1))
    done
}
