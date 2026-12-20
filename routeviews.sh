#!/usr/bin/env bash
# Copies BGP data from the RouteViews archive to a local directory
# and checks it for missing or empty months.
#
# Requires bash 4.4+, curl, jq, and rsync 3.2.4+. Also requires
# the GNU or BSD versions of date and find.

set -eu

# The script uses the C locale, so that string comparisons,
# regex ranges, and case conversions behave the same whatever locale
# the environment sets.
export LC_ALL=C

# Bash 4.4 is the first version that can expand an empty array
# under `set -u`, as when EXCLUDED_COLLECTORS is empty.
if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
    echo "ERROR: bash 4.4+ required, but this is bash ${BASH_VERSION}" >&2
    exit 1
fi

# Every command needs curl and jq to fetch and parse the collector list.
for tool in curl jq; do
    if ! command -v "$tool" >/dev/null; then
        echo "ERROR: ${tool} required, but it is not in PATH" >&2
        exit 1
    fi
done

# ----------------------------------------------------------------------
# Configuration
# ----------------------------------------------------------------------
# The RouteViews archive, as an rsync module.
SOURCE_HOST="archive2.routeviews.org::routeviews"

# The RouteViews API endpoint that lists the collectors and the times
# of each one's oldest and latest dumps.
API_URL="https://api.routeviews.org/guest/meta/collectors"

# The local directory that the copy and mirror commands write to,
# and that the check command inspects. These commands require it
# in the environment, because no default suits every host. The script
# never creates it. For example:
#   DEST_BASE=/data/routeviews routeviews.sh copy ribs
DEST_BASE="${DEST_BASE:-}"

# The owner and group that the copy and mirror commands give
# to every file and directory that they copy. They default to the UID
# and primary GID of the current user. Only root can choose
# another owner, or a group that the current user is not in.
# For example, as root:
#   RSYNC_OPTS="" DEST_UID=10940 DEST_GID=10940 routeviews.sh copy ribs
DEST_UID="${DEST_UID:-$(id -u)}"
DEST_GID="${DEST_GID:-$(id -g)}"

# The window of calendar months that the copy and check commands cover.
# By default, it holds the previous and current months.
# LOOKBACK_MONTHS selects the oldest month, counted back
# from the current month in UTC. LOOKBACK_END_MONTHS selects
# the newest month, counted the same way. For example, to copy ribs
# from 6 through 3 months ago:
#   RSYNC_OPTS="" LOOKBACK_MONTHS=6 LOOKBACK_END_MONTHS=3 routeviews.sh copy ribs
LOOKBACK_MONTHS="${LOOKBACK_MONTHS:-1}"
LOOKBACK_END_MONTHS="${LOOKBACK_END_MONTHS:-0}"

# Extra options that the copy and mirror commands pass to rsync.
# The script splits the value on whitespace, so an option cannot contain
# whitespace, even in quotes. If RSYNC_OPTS is unset, it defaults
# to --dry-run, so rsync only lists the changes that it would make.
# Any value, even an empty one, replaces the default. To set
# other options and still only list the changes, include --dry-run
# among them. For example, to let the copy command make the changes:
#   RSYNC_OPTS="" routeviews.sh copy ribs
RSYNC_OPTS="${RSYNC_OPTS-"--dry-run"}"

# The list command labels a collector as inactive when its latest dump
# is more than this many days old or it has no dump.
CUTOFF_DAYS=60

# Hard-coded names of collectors to exclude from every command.
# For example:
#   EXCLUDED_COLLECTORS=( "route-views3" "route-views.sg" )
EXCLUDED_COLLECTORS=( )

# ----------------------------------------------------------------------
# Portable Date Helpers
#   RouteViews names its month directories and dump files in UTC,
#   so the script does its date math in UTC too.
#
#   The script reads the current time into NOW at the start of a run.
#   It derives every date relative to the current time from NOW.
#   Every part of a run then agrees on the current month,
#   even if a new month starts during the run.
#
#   GNU date, on Linux, formats a time with `-d "@<seconds>"` and takes
#   a relative date such as `-d "2026-12-01 -3 months"`. BSD date,
#   on macOS, formats a time with `-r <seconds>` and takes an adjustment
#   such as `-v-3m`. The script detects the flavor once, by testing
#   `date -d "@0"`, a form that GNU date accepts and BSD date rejects.
#
#   Month math starts from the 1st of the month, so that both flavors
#   agree at the end of a month. On the 31st, `-d "1 month ago"`
#   in GNU date can land in the current month, while `-v-1m` in BSD date
#   clamps the day to the end of the previous month.
# ----------------------------------------------------------------------
export TZ=UTC

# The current time, in seconds since the epoch.
NOW=$(date +%s)

if date -d "@0" +%Y >/dev/null 2>&1; then
    DATE_FLAVOR="gnu"
else
    DATE_FLAVOR="bsd"
fi

# ----------------------------------------------------------------------
# date_months_ago <count>
#   Prints the month <count> months before the month of NOW, as YYYY.MM.
# ----------------------------------------------------------------------
date_months_ago() {
    if [ "$DATE_FLAVOR" = "gnu" ]; then
        date -d "$(date -d "@${NOW}" +%Y-%m-01) -$1 months" +%Y.%m
    else
        date -r "$NOW" -v1d -v-"$1"m +%Y.%m
    fi
}

# ----------------------------------------------------------------------
# date_format <seconds>
#   Prints <seconds> since the epoch as YYYY-MM-DD HH:MM:SS.
#   Both GNU find and BSD find accept the output in a -newermt test,
#   and read it in UTC because TZ is UTC.
# ----------------------------------------------------------------------
date_format() {
    if [ "$DATE_FLAVOR" = "gnu" ]; then
        date -d "@$1" '+%Y-%m-%d %H:%M:%S'
    else
        date -r "$1" '+%Y-%m-%d %H:%M:%S'
    fi
}

# ----------------------------------------------------------------------
# discover_collectors [category]
#   Populates four globals from the collectors that the API lists:
#   - $collectors: sorted array of collector names
#   - $collector_start: associative array mapping each collector name
#     to the month of its oldest dump, as YYYY.MM
#   - $collector_end: associative array mapping each collector name
#     to the month of its latest dump, as YYYY.MM
#   - $collector_latest: associative array mapping each collector name
#     to the time of its latest dump, in seconds since the epoch
#
#   The API lists dump times for each of a collector's data types,
#   such as "ribs" and "updates". In this script, a collector has
#   no dump in a data type unless both of the data type's dump times
#   are strings of digits or numbers written with digits only.
#
#   With a category, the associative arrays reflect only the dump times
#   of the data type that it names. The globals then omit any collector
#   with no dump in it. Without a category, the associative arrays
#   reflect the dump times of every data type with a dump. The globals
#   then keep a collector with no dump, and the associative arrays map
#   it to empty strings.
#
#   The globals also omit any collector in EXCLUDED_COLLECTORS
#   or with an unsafe name. Exits non-zero if it cannot fetch or parse
#   the API's response, or if no collectors remain.
# ----------------------------------------------------------------------
discover_collectors() {
    local category="${1:-}"
    local response rows row name start end latest excl

    collectors=()
    declare -gA collector_start
    declare -gA collector_end
    declare -gA collector_latest

    # curl and jq run as separate steps, so that an error message names
    # the step that failed.
    #
    # The loop retries after any failure, up to 3 times,
    # 10 seconds apart, so that a brief outage does not stop the script.
    # curl's --retry treats some brief failures, such as a DNS error,
    # as permanent. With output to a pipe, curl's --retry-all-errors
    # cannot discard the partial output of a failed attempt.
    local retries=3
    until response=$(curl -sSf --connect-timeout 30 --max-time 120 "$API_URL"); do
        if (( retries == 0 )); then
            echo "ERROR: failed to fetch ${API_URL}" >&2
            exit 1
        fi
        retries=$(( retries - 1 ))
        sleep 10
    done
    if ! rows=$(jq -r --arg category "$category" '
            .data.collectors
            | to_entries
            | sort_by(.key)[]
            # With a category, the filter considers only that data type.
            # Otherwise, it considers all data types. The ? yields nothing
            # for a collector whose dataTypes is null or missing.
            | [ if $category == "" then .value.dataTypes[]?
                else .value.dataTypes[$category] // empty end
                # select drops a data type unless both dump times are strings
                # of digits or numbers written with digits only.
                # tostring leaves a string as it is and turns a number
                # into its JSON text. Without this test,
                # a null or malformed dump time would make tonumber fail,
                # and jq would exit with an error.
                | select([.oldestDumpTime, .latestDumpTime]
                         | all(tostring | test("^[0-9]+$")))
              ] as $types
            | if ($types | length) > 0 then
                ([$types[].oldestDumpTime | tonumber] | min) as $oldest
                | ([$types[].latestDumpTime | tonumber] | max) as $latest
                # strftime formats a time in UTC.
                | [.key, ($oldest | strftime("%Y.%m")),
                   ($latest | strftime("%Y.%m")), $latest]
              elif $category == "" then
                # For a row of just the name, the read builtin sets start,
                # end, and latest to empty strings.
                [.key]
              else
                empty
              end
            | @tsv
          ' <<< "$response"); then
        echo "ERROR: failed to parse the response from ${API_URL}" >&2
        exit 1
    fi
    if [ -z "$rows" ]; then
        echo "ERROR: collector discovery returned no results" >&2
        exit 1
    fi

    while IFS= read -r row; do
        # Tab is an IFS whitespace character, so read would skip
        # an empty name and set name to the next field. The loop
        # therefore takes the name from the row, up to its first tab.
        # No field holds a raw tab, because @tsv escapes each one.
        name="${row%%$'\t'*}"
        # Each name becomes a path component. The loop skips
        # an unsafe name, such as "..", which could escape DEST_BASE.
        if ! [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
            printf 'WARNING: skipping a collector with an unsafe name: %q\n' "$name" >&2
            continue
        fi
        # The loop also skips each name in EXCLUDED_COLLECTORS.
        for excl in "${EXCLUDED_COLLECTORS[@]}"; do
            [ "$name" = "$excl" ] && continue 2
        done
        # Every field after the name is a month or a time, never empty,
        # so read now splits the row exactly.
        IFS=$'\t' read -r name start end latest <<< "$row"
        collectors+=( "$name" )
        collector_start[$name]="$start"
        collector_end[$name]="$end"
        collector_latest[$name]="$latest"
    done <<< "$rows"

    if [ "${#collectors[@]}" -eq 0 ]; then
        echo "ERROR: every collector is excluded or has an unsafe name" >&2
        exit 1
    fi
}

# ----------------------------------------------------------------------
# make_month_list
#   Populates the global array $months with the months
#   from LOOKBACK_MONTHS through LOOKBACK_END_MONTHS months ago,
#   as YYYY.MM, oldest first. Exits non-zero if the window is invalid.
# ----------------------------------------------------------------------
make_month_list() {
    if ! [[ "$LOOKBACK_MONTHS" =~ ^[0-9]+$ && "$LOOKBACK_END_MONTHS" =~ ^[0-9]+$ ]]; then
        echo "ERROR: LOOKBACK_MONTHS and LOOKBACK_END_MONTHS" \
            "must be non-negative integers" >&2
        exit 1
    fi
    # 10# forces base 10, so that bash does not read "08" as octal.
    if (( 10#$LOOKBACK_END_MONTHS > 10#$LOOKBACK_MONTHS )); then
        echo "ERROR: LOOKBACK_END_MONTHS (${LOOKBACK_END_MONTHS})" \
            "exceeds LOOKBACK_MONTHS (${LOOKBACK_MONTHS})" >&2
        exit 1
    fi

    local i
    months=()
    for i in $(seq "$LOOKBACK_MONTHS" -1 "$LOOKBACK_END_MONTHS"); do
        months+=( "$(date_months_ago "$i")" )
    done
}

# ----------------------------------------------------------------------
# resolve_collectors [collector]
#   Sets the global array $target_collectors to the collectors
#   to act on. With no argument, sets the array
#   to every discovered collector. With an argument, even an empty one,
#   verifies that the name is a discovered collector and sets the array
#   to just that name. Exits non-zero otherwise. Must run
#   after discover_collectors.
# ----------------------------------------------------------------------
resolve_collectors() {
    if [ "$#" -eq 0 ]; then
        target_collectors=( "${collectors[@]}" )
        return
    fi

    local requested="$1"
    local c
    for c in "${collectors[@]}"; do
        if [ "$c" = "$requested" ]; then
            target_collectors=( "$requested" )
            return
        fi
    done

    # %q prints an empty name as ''.
    printf 'ERROR: not a collector that this command acts on: %q\n' "$requested" >&2
    exit 1
}

# ----------------------------------------------------------------------
# require_rsync
#   Exits non-zero unless rsync is version 3.2.4 or later. Before 3.2.4,
#   --chown took effect only with -o and -g, which run_rsync omits.
# ----------------------------------------------------------------------
require_rsync() {
    # Builds from Git print a version such as "v3.2.4-12-gabcdef12".
    local pattern='^rsync +version +v?([0-9]+)\.([0-9]+)\.([0-9]+)'
    local version=0

    if [[ "$(rsync --version 2>/dev/null)" =~ $pattern ]]; then
        # X.Y.Z becomes one integer, such as 3002004 for 3.2.4.
        version=$(( BASH_REMATCH[1] * 1000000 + BASH_REMATCH[2] * 1000 + BASH_REMATCH[3] ))
    fi
    if (( version < 3002004 )); then
        echo "ERROR: rsync 3.2.4+ required, for --chown without -o and -g" >&2
        exit 1
    fi
}

# ----------------------------------------------------------------------
# require_owner
#   Exits non-zero unless rsync can set the owner DEST_UID
#   and the group DEST_GID. Without root, rsync can set
#   only the current user's UID and the GID of a group
#   that the current user is in. It skips any other owner or group
#   without an error.
# ----------------------------------------------------------------------
require_owner() {
    if [ "$(id -u)" -eq 0 ]; then
        return
    fi
    if [ "$DEST_UID" != "$(id -u)" ]; then
        echo "ERROR: DEST_UID (${DEST_UID}) differs from the current user's UID" >&2
        echo "       Only root can set another owner" >&2
        exit 1
    fi
    if [[ " $(id -G) " != *" ${DEST_GID} "* ]]; then
        echo "ERROR: DEST_GID (${DEST_GID}) is not the GID of a group" \
            "that the current user is in" >&2
        echo "       Only root can set that group" >&2
        exit 1
    fi
}

# ----------------------------------------------------------------------
# require_dest_base
#   Exits non-zero unless DEST_BASE is a directory. It may be missing
#   because the filesystem that holds it is not mounted.
#
#   Without this check, rsync would fail, because it creates
#   only the last component of its destination path. With --dry-run,
#   rsync would instead succeed and list every file as new.
#   The check command would report every directory as missing.
#   If the window holds only the current month, it would warn
#   and succeed.
# ----------------------------------------------------------------------
require_dest_base() {
    if [ -z "$DEST_BASE" ]; then
        echo "ERROR: DEST_BASE is empty or unset" >&2
        echo "       Set it in the environment to the local directory" >&2
        exit 1
    fi
    if [ ! -d "$DEST_BASE" ]; then
        echo "ERROR: DEST_BASE (${DEST_BASE}) is not a directory" >&2
        echo "       Check that the filesystem that holds it is mounted" >&2
        exit 1
    fi
}

# ----------------------------------------------------------------------
# run_rsync <source> <dest> [option...]
#   Copies <source> to <dest> with fixed options, followed by RSYNC_OPTS
#   and then the given options, such as filter rules.
#
#   The filter rules apply in order, and the first match wins.
#   --exclude=".*" skips hidden files and directories at any depth,
#   such as the temporary files of an upload in progress.
#   It comes first, so no later rule can include them. Filter rules
#   in RSYNC_OPTS come next and override the given ones.
#
#   -rlpt: acts as -a without -D, -g, and -o. Leaving out -D stops rsync
#   from creating device files and special files that the server lists.
#   --chown: sets the owner and group of every file and directory
#   that rsync copies, even if it is already up to date. It implies -o
#   and -g.
#   --chmod: with -p, replaces the server's modes. Every directory
#   that rsync copies gets mode 0755, and every file gets 0644,
#   even if it is already up to date.
#   --safe-links: skips every symlink that points
#   outside the copied tree, including every absolute symlink.
#   --contimeout, --timeout: limit how long rsync waits for the server.
# ----------------------------------------------------------------------
run_rsync() {
    local source="$1"
    local dest="$2"
    shift 2

    # The shell splits RSYNC_OPTS on whitespace. `set -f` stops it
    # from matching a wildcard in an option, such as --exclude=*.tmp,
    # against the names of files in the current directory.
    local -a extra_opts
    set -f
    # shellcheck disable=SC2206
    extra_opts=( $RSYNC_OPTS )
    set +f

    rsync \
        -rlpt \
        -vzi \
        --chown="${DEST_UID}:${DEST_GID}" \
        --chmod=D755,F644 \
        --safe-links \
        --contimeout=60 \
        --timeout=600 \
        --exclude=".*" \
        "${extra_opts[@]}" \
        "$@" \
        "$source" \
        "$dest"
}

# ----------------------------------------------------------------------
# has_file <dir> [find-test...]
#   Succeeds if <dir> holds a regular file that passes the given tests.
#   Hidden files do not count, nor do files in hidden subdirectories.
#   An interrupted rsync can leave a hidden temporary file.
#   With --delay-updates, it can also leave a file
#   in its holding directory, ".~tmp~" by default.
# ----------------------------------------------------------------------
has_file() {
    local dir="$1"
    shift

    # `-mindepth 1` keeps find from pruning <dir>, even if it is ".".
    [ -n "$(find "$dir" -mindepth 1 -name '.*' -prune -o -type f "$@" -print -quit)" ]
}

# ----------------------------------------------------------------------
# cmd_list
#   Prints the collectors, one per line. Labels a collector as inactive
#   when its latest dump is more than CUTOFF_DAYS days old or it has
#   no dump.
# ----------------------------------------------------------------------
cmd_list() {
    discover_collectors

    local name latest
    # Seconds since the epoch omit leap seconds, so every day has
    # exactly 86400 of them.
    local cutoff=$(( NOW - CUTOFF_DAYS * 86400 ))

    for name in "${collectors[@]}"; do
        # A collector with no dump has an empty time.
        latest="${collector_latest[$name]}"
        if [ -z "$latest" ] || (( latest < cutoff )); then
            echo "${name} (inactive)"
        else
            echo "$name"
        fi
    done
}

# ----------------------------------------------------------------------
# cmd_copy <category> [collector]
#   Copies the dumps in one category, "ribs" or "updates",
#   for each month in the window, from every discovered collector
#   or from one named collector. Runs one rsync per collector.
#   Exits non-zero at the end if rsync fails for any collector.
# ----------------------------------------------------------------------
cmd_copy() {
    local category="$1"
    local subdir="${category^^}"
    shift

    require_rsync
    require_owner
    require_dest_base
    make_month_list
    discover_collectors "$category"
    resolve_collectors "$@"

    local failures=0
    local collector month
    local -a month_filters

    for collector in "${target_collectors[@]}"; do
        month_filters=()
        for month in "${months[@]}"; do
            # The loop skips any month before this collector's oldest dump
            # in the category or after its latest one.
            [[ "$month" < "${collector_start[$collector]}" ]] && continue
            [[ "$month" > "${collector_end[$collector]}" ]] && continue

            month_filters+=(
                --include="/bgpdata/${month}/"
                --include="/bgpdata/${month}/${subdir}/***"
            )
        done
        # The loop skips a collector with no month left to copy.
        [ "${#month_filters[@]}" -eq 0 ] && continue

        echo
        echo "==> copying ${subdir} of ${collector} at $(date)"
        echo
        # The source is the collector's directory, and the filter rules
        # select each month's subdirectory for the category.
        # When the server lacks a month or its subdirectory, the rules
        # select no file for it, and rsync succeeds.
        #
        # rsync also copies each month directory, the bgpdata directory,
        # and the collector's directory, and sets the owner, group,
        # and mode of each. It creates the collector's directory if it
        # does not exist yet.
        if ! run_rsync \
                "${SOURCE_HOST}/${collector}/" \
                "${DEST_BASE}/${collector}" \
                --include="/bgpdata/" \
                "${month_filters[@]}" \
                --exclude="*"
        then
            echo "ERROR: rsync failed for ${subdir} of ${collector}" >&2
            failures=$(( failures + 1 ))
        fi
    done

    if [ "$failures" -gt 0 ]; then
        echo "ERROR: rsync failed for ${failures} collector(s)" >&2
        exit 1
    fi
}

# ----------------------------------------------------------------------
# cmd_mirror [collector]
#   Copies the whole directory of every discovered collector,
#   active or inactive, or of one named collector, with every month
#   of data. Ignores LOOKBACK_MONTHS and LOOKBACK_END_MONTHS.
#   Runs one rsync per collector. Exits non-zero at the end if rsync
#   fails for any collector.
#
#   With --delete in RSYNC_OPTS, rsync also deletes each local file
#   and directory that the server lacks. It spares hidden ones,
#   because --exclude=".*" protects them.
# ----------------------------------------------------------------------
cmd_mirror() {
    require_rsync
    require_owner
    require_dest_base
    discover_collectors
    resolve_collectors "$@"

    local failures=0
    local collector

    for collector in "${target_collectors[@]}"; do
        echo
        echo "==> mirroring ${collector} at $(date)"
        echo
        if ! run_rsync \
                "${SOURCE_HOST}/${collector}/" \
                "${DEST_BASE}/${collector}"
        then
            echo "ERROR: rsync failed for ${collector}" >&2
            failures=$(( failures + 1 ))
        fi
    done

    if [ "$failures" -gt 0 ]; then
        echo "ERROR: rsync failed for ${failures} collector(s)" >&2
        exit 1
    fi
}

# ----------------------------------------------------------------------
# cmd_check <category> [collector]
#   Inspects the local copy of one category, "ribs" or "updates",
#   for each month in the window, from every discovered collector
#   or from one named collector. Exits non-zero if a past month
#   is missing or empty. Warns, without failing, if the current month
#   is missing or has no recent file. A file is recent if it is newer
#   than 24 hours before the collector's latest dump in the category.
#   Does not look for individual missing dumps, so a past month passes
#   if it holds at least one file.
# ----------------------------------------------------------------------
cmd_check() {
    local category="$1"
    local subdir="${category^^}"
    shift

    require_dest_base
    make_month_list
    discover_collectors "$category"
    resolve_collectors "$@"

    # The window's newest month is the current month
    # only when LOOKBACK_END_MONTHS is 0.
    local current_month
    current_month=$(date_months_ago 0)
    local errors=0
    local warnings=0
    local month collector rel_path dest_dir since

    for month in "${months[@]}"; do
        for collector in "${target_collectors[@]}"; do
            # The loop skips any month before this collector's oldest dump
            # in the category or after its latest one.
            [[ "$month" < "${collector_start[$collector]}" ]] && continue
            [[ "$month" > "${collector_end[$collector]}" ]] && continue

            rel_path="${collector}/bgpdata/${month}/${subdir}"
            dest_dir="${DEST_BASE}/${rel_path}"

            if [ "$month" = "$current_month" ]; then
                # Current month: cmd_check warns if the directory is missing
                # or has no file newer than 24 hours before the latest dump
                # in the category that the API lists for the collector.
                # The server gives each file a modification time
                # at or soon after its dump, and rsync preserves that time.
                # A warning therefore suggests that copying has stalled.
                # The 24 hours allow for the time between a dump
                # and the next run that copies it.
                since=$(date_format $(( ${collector_latest[$collector]} - 24 * 3600 )))
                if [ ! -d "$dest_dir" ]; then
                    printf 'WARN\t%s\tdirectory missing\n' "$rel_path"
                    warnings=$(( warnings + 1 ))
                elif ! has_file "$dest_dir" -newermt "$since"; then
                    printf 'WARN\t%s\tno file newer than %s UTC\n' "$rel_path" "$since"
                    warnings=$(( warnings + 1 ))
                fi
            else
                # Past month: cmd_check reports an error if the directory
                # is missing or has no file, which suggests that the month
                # was never copied or that the server lacks the month.
                if [ ! -d "$dest_dir" ]; then
                    printf 'ERROR\t%s\tdirectory missing\n' "$rel_path"
                    errors=$(( errors + 1 ))
                elif ! has_file "$dest_dir"; then
                    printf 'ERROR\t%s\tdirectory empty\n' "$rel_path"
                    errors=$(( errors + 1 ))
                fi
            fi
        done
    done

    echo "Summary: ${errors} error(s), ${warnings} warning(s)"

    if [ "$errors" -gt 0 ]; then
        exit 1
    fi
}

# ----------------------------------------------------------------------
# Dispatch
# ----------------------------------------------------------------------
usage() {
    cat >&2 <<'EOF'
Usage:
  routeviews.sh list                              List collectors, labeling inactive ones
  routeviews.sh copy  <ribs|updates> [collector]  Copy one category
  routeviews.sh check <ribs|updates> [collector]  Inspect the local copy of one category
  routeviews.sh mirror [collector]                Copy whole collector directories

The copy and check commands require a category:
  ribs     RIB dumps in RIBS/: full routing-table snapshots, every 2 hours
  updates  update dumps in UPDATES/: incremental updates, every 15 minutes
EOF
    exit 2
}

# ----------------------------------------------------------------------
# validate_category <category>
#   Verifies that the category is "ribs" or "updates". Prints usage
#   and exits otherwise.
# ----------------------------------------------------------------------
validate_category() {
    case "${1:-}" in
        ribs|updates) ;;
        *) usage ;;
    esac
}

command="${1:-}"
[ "$#" -gt 0 ] && shift

case "$command" in
    list)
        [ "$#" -gt 0 ] && usage
        cmd_list
        ;;
    copy)
        { [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; } && usage
        validate_category "$1"
        cmd_copy "$@"
        ;;
    check)
        { [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; } && usage
        validate_category "$1"
        cmd_check "$@"
        ;;
    mirror)
        [ "$#" -gt 1 ] && usage
        cmd_mirror "$@"
        ;;
    *)
        usage
        ;;
esac
