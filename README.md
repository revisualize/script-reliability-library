# script-reliability-library

[![ci](https://github.com/revisualize/script-reliability-library/actions/workflows/ci.yml/badge.svg)](https://github.com/revisualize/script-reliability-library/actions/workflows/ci.yml)
[![test](https://github.com/revisualize/script-reliability-library/actions/workflows/test.yml/badge.svg)](https://github.com/revisualize/script-reliability-library/actions/workflows/test.yml)
[![shellcheck](https://github.com/revisualize/script-reliability-library/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/revisualize/script-reliability-library/actions/workflows/shellcheck.yml)
[![bash-compat](https://github.com/revisualize/script-reliability-library/actions/workflows/bash-compat.yml/badge.svg)](https://github.com/revisualize/script-reliability-library/actions/workflows/bash-compat.yml)
[![markdown-lint](https://github.com/revisualize/script-reliability-library/actions/workflows/markdown-lint.yml/badge.svg)](https://github.com/revisualize/script-reliability-library/actions/workflows/markdown-lint.yml)
[![links](https://github.com/revisualize/script-reliability-library/actions/workflows/links.yml/badge.svg)](https://github.com/revisualize/script-reliability-library/actions/workflows/links.yml)
[![content-policy](https://github.com/revisualize/script-reliability-library/actions/workflows/content-policy.yml/badge.svg)](https://github.com/revisualize/script-reliability-library/actions/workflows/content-policy.yml)
[![license: all rights reserved](https://img.shields.io/badge/license-all%20rights%20reserved-lightgrey)](LICENSE)

**Project page:** [revisualized.com/projects/script-reliability-library](https://revisualized.com/projects/script-reliability-library)

Shared reliability plumbing for operational shell scripts. Source it once, call `reliability_initialize`, and get consistent logging, dependency checks, single-instance locking, temporary directory cleanup, and retry with backoff without re-implementing them in every script you write.

This is a library, not a program. You source `reliability_library.sh` from your own script; you do not execute it directly. Every name it sets is prefixed `reliability_`, the variables local to its functions included, so your script's own names, read-only ones too, stay clear of it. No public repository sources it yet: the author's other tools still carry their own copies of the same plumbing.

One rule runs through every function: a call that could not do its job says so and exits or returns 2. A dependency check given no names, a retry given no command, a lock that is held or cannot be opened, and a log line that could not be written all stop with a message, because a run that did nothing never reports success. Two statuses are not the library's own: a run that would have exited 0 exits 1 when a temporary directory could not be removed, and `reliability_run_with_retry` returns the command's own status when it gives up.

Call every function from the main shell of your script, never inside `( )`, `$( )`, or a pipeline. A subshell gets its own copy of the library's state, so an exit there ends only the subshell, a lock taken there is released when the subshell ends, and a directory registered there is lost.

## What it gives you

- `reliability_initialize <tool_name> <log_file>` sets the tool name and log destination and installs the library's EXIT trap, `reliability_handle_exit`. Call it before anything else, from the main shell of your script. An EXIT trap your script set earlier is kept and runs after the library's cleanup, with the status the script is ending with in `${?}`: its own, or 1 when it would have been 0 and a directory could not be removed. Calling it twice, or sourcing the file twice in the same shell, keeps that trap and every registered directory; a trap your script has cleared with `trap - EXIT` since then is forgotten; state of the same names inherited from the environment, across `exec` too, is discarded. It returns 2 and changes nothing when it is not given both arguments or one is empty, when it cannot read the existing trap, or when it is called in a subshell, where an EXIT trap it set would run when the subshell ends and remove the main shell's directories.
- `reliability_log_message` writes an ISO-8601 timestamped, tool-tagged line to the log file, and mirrors it to syslog through `logger` when that is available. One call is one line: a line break in the message or the tool name is written as `\n`, and a carriage return as `\r`. When the line cannot be written, or GNU `date` gives no timestamp, it says so on standard error and returns 2. The syslog copy is best effort: a missing or failing `logger` does not change the result.
- `reliability_require_commands <command...>` checks that the commands you depend on exist, and exits 2 with a clear error listing every one that is missing rather than failing halfway through a run. Given no names, it exits 2 and says nothing was checked. It finds commands with `command -v`, so a shell function or builtin of the same name also counts as present.
- `reliability_acquire_lock <lock_file>` takes a `flock` on a lock file so a second copy of your script stops instead of running concurrently. The second copy exits 2 and writes "Did not run: <lock_file> is held by another process" to standard error and the log, so a scheduler sees that the run did nothing. A lock file that cannot be opened also exits 2, with its own message, and so does a lock path that is a symbolic link or anything other than a regular file when the library checks it, so a link planted ahead of time in a shared directory such as `/run/lock` is refused. The link check runs again after the open, but a path swapped between the two checks can still be followed, so a directory only your script's user can write to is the safer place for a lock file. An existing lock file is opened without being emptied. It lets the shell assign a free descriptor rather than hardcoding one, so it will not collide with a descriptor your script is already using. A script takes one lock: a second call exits 2 and says the script already holds one. The lock belongs to the open file, not its name, and is released when the last descriptor for it closes. That happens when your script exits, unless a background process it started still holds an inherited copy; start a long-running child as `long_running_helper {reliability_lock_descriptor}>&- &` to close its copy. Deleting or replacing the lock file while scripts use it lets two copies run, each holding a lock on a different file.
- `reliability_create_temporary_directory <variable_name>` makes a temporary directory, stores its path in the variable you name, and registers it for removal when the script exits. The name must be a plain shell variable name that does not start with `reliability_`, and the variable must hold the path as given: a read-only variable, a name reference, an array, and a variable with any attribute other than export are refused with return status 2 before any directory is made. A shell variable that takes the path and does not keep it, such as `BASH_COMMAND`, also returns 2, and the directory made for it is removed. Bash 4.3 does not report the attributes of a variable that has no value yet: there, such an array takes the path as its first element. When `mktemp` cannot create the directory, it says so and returns 2. The path is stored in full even when `TMPDIR` is relative. Cleanup removes whatever is at that path, so do not rename or replace the directory, or a directory above it, while the script runs. The path goes into whatever variable you name, so do not name one the shell itself uses, such as `PATH` or `IFS`. Call it in the main shell, never inside `$( )` or a pipeline: a registration made in a subshell is lost when the subshell ends.
- `reliability_run_with_retry <max_attempts> <base_delay> <command...>` retries a failing command with exponential backoff, adding 0 to 2 seconds of jitter to each delay (with a base delay of 0, too), and returns the command's own exit status when it finally gives up. A shell function passed as the command runs with `set -e` set aside, as Bash does for any command tested with `&&`, so it has to return its own failures. Called with fewer than three arguments, it runs nothing and returns 2. When a delay itself fails, it stops without another attempt and returns 2. Each failed attempt and the final give-up write the command line, its arguments included, to the log and to syslog, so keep secrets such as tokens out of the arguments.

## Usage

```bash
#!/usr/bin/env bash
set -euo pipefail
source /path/to/reliability_library.sh

reliability_initialize "my_tool" "/var/log/my_tool.log"
reliability_require_commands curl jq flock
reliability_acquire_lock "/var/lib/my_tool/my_tool.lock"   # a directory only this user can write to

reliability_create_temporary_directory work_directory
reliability_run_with_retry 5 2 curl -fsS https://example.internal/health -o "${work_directory}/health.json"
reliability_log_message "health captured"
```

When the script ends, normally, through `exit`, or through a signal the shell can catch, the EXIT trap removes every registered temporary directory, runs an EXIT trap your script set before `reliability_initialize`, and then ends the script with its own exit status. Your kept trap runs to its end with `set -e` set aside, so a failing command in it does not change the status; a kept trap that calls `exit` itself ends the script with the status it names, and a `return` in it ends only the trap. An unset variable under `set -u` is different: Bash ends the script right there, with the status it was exiting with, so a failed cleanup then shows only in its message. It runs inside the library's handler function, so there are no positional parameters there (`${#}` is 0, and `${1}` is unset), and a directory it creates is not removed. A directory it could not remove is named on standard error and in the log, and a run that would have exited 0 exits 1. A process killed with SIGKILL runs no trap and leaves its directories behind, and so does a script that replaces itself with `exec`, whose new program also keeps the lock. Set any EXIT trap of your own before calling `reliability_initialize`: a trap set afterwards replaces the library's, and then your trap should call `reliability_run_cleanup` itself.

A systemd timer does not start a second copy of a service that is still running (systemd.timer(5)). The lock matters when separate units, a cron entry, or a manual run share it. When those overlap on purpose, the held-lock exit 2 marks each skipped service run as failed. Add `SuccessExitStatus=2` to the service's `[Service]` section, and systemd counts exit 2 from the main process as a successful end (systemd.service(5)). That setting accepts every exit 2 the library gives, a missing command and a lock file that cannot be opened included, and any 2 your own script ends with, so the message on standard error, which the log also gets when it can be written, is where you tell them apart. Leave it out when overlap should never happen.

## Requirements

Linux only. Bash 4.3 or newer: `reliability_create_temporary_directory` returns its path through a `local -n` name reference, which Bash 4.3 introduced, and `reliability_acquire_lock` lets the shell choose a descriptor with `exec {name}>>`, which Bash 4.1 introduced. Under an older Bash the file loads nothing, says so, and returns 2 at the line that sources it; a script without `set -e` has to check that status itself. GNU `date` for `date --iso-8601=seconds` (BSD and macOS `date` do not accept it), plus `mktemp`, `rm`, and `sleep` from GNU coreutils, and `flock` from util-linux for `reliability_acquire_lock`. `logger` is used when present.

## Tests

```bash
bash test/run_all_tests.sh;
```

The harness runs the bats suite in `test/`, counts the tests that executed (a skipped test does not count), and fails if that count is zero. The 66 tests cover every public function: the log line, its timestamp, and the text sent to `logger`, a log file that cannot be written, a timestamp `date` could not give, or gave empty, a failing `logger`, a message and a tool name with line breaks, the dependency check with missing commands (one starting with a dash), with no names, and with a log it cannot write, temporary directory creation, the refused variable names, variables, and attributes, a variable that does not keep the path, the caller's own `BASH_REMATCH`, a failed `mktemp`, a relative `TMPDIR`, cleanup, a directory cleanup cannot remove, and a path reused after cleanup, the exit status a script ends with under `set -e` and without it, a caller EXIT trap set before initialization (its status, its quoting, a failing trap under `set -e`, a trap that uses `return`, a trap that sources the library again, initializing twice, sourcing twice, a subshell, a process substitution, a trap that calls the library's own handler, state inherited from the environment and across `exec`), initialization with missing or empty arguments and the state a refusal leaves, POSIX mode, the retry success, exhaustion, failed delay, and missing-command paths, a retried function whose own variables have plain names, read-only caller variables with plain names, and the lock when it is held, when it cannot be opened, when `flock` itself fails, when an existing lock file has contents to keep, when the path is a symbolic link or a FIFO, when the script asks for a second lock, and after its holder exits. Three refusals have no test in the suite: the unreadable trap form, which no tested Bash release produces; a lock path that becomes a symbolic link while it is being opened; and the stop on a Bash older than 4.3, which was checked by hand on Bash 4.2.0. Most tests run a small caller script in a fresh `bash` process. `logger` is replaced by a stub on `PATH`, so the suite writes nothing to the system log; it creates temporary files and directories and removes them.

## Continuous integration

Each badge above is its own GitHub Actions workflow in `.github/workflows/`. Every workflow runs on each push and pull request, can be re-run by hand from the Actions tab, and links to its run history.

| Workflow | A green badge means |
|---|---|
| [`ci`](https://github.com/revisualize/script-reliability-library/actions/workflows/ci.yml) | `bash test/run_all_tests.sh` passed in both jobs of the shared workflow matrix (Python 3.9 and 3.12; this tool itself uses no Python) and reported a non-zero count of executed tests, and shellcheck found nothing at style severity. |
| [`test`](https://github.com/revisualize/script-reliability-library/actions/workflows/test.yml) | `bash test/run_all_tests.sh` passed in both jobs of the shared workflow matrix (Python 3.9 and 3.12; this tool itself uses no Python). The run fails if any suite fails or if zero tests executed, and the job summary lists each suite with its test count. |
| [`shellcheck`](https://github.com/revisualize/script-reliability-library/actions/workflows/shellcheck.yml) | Every `.sh` file outside `test/fixtures/` parses with `bash -n` and has no shellcheck findings at style severity. The bats suite is not a `.sh` file and is not linted. |
| [`bash-compat`](https://github.com/revisualize/script-reliability-library/actions/workflows/bash-compat.yml) | The test suite passed under every Bash release from the floor stated in Requirements through 5.3, each built from its release source. |
| [`markdown-lint`](https://github.com/revisualize/script-reliability-library/actions/workflows/markdown-lint.yml) | Every Markdown file passes markdownlint. |
| [`links`](https://github.com/revisualize/script-reliability-library/actions/workflows/links.yml) | Every link in every Markdown file resolved on the latest run. It also runs weekly, because a link can break with no commit here. |
| [`content-policy`](https://github.com/revisualize/script-reliability-library/actions/workflows/content-policy.yml) | Every tracked file meets the publishing rules: UTF-8, LF line endings, no em dashes, scripts documented as `bash name.sh`, and vendor-neutral wording. |

A badge reports the latest run of those checks. What the tool needs on your own host is listed under Requirements.

## License and use

See [LICENSE](LICENSE). All rights reserved, with one permission: you may clone this repository and run its code in a lab of your own, as the project page describes.

The full body of work is at **[revisualized.com](https://revisualized.com)**.
