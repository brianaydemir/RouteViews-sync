# RouteViews Sync

`routeviews.sh` copies BGP data from the RouteViews archive
to a local directory and checks it for gaps.

Each collector's data in the RouteViews archive is a series of dumps,
one file per dump. Each dump belongs to one of two categories:

- `ribs`: RIB dumps, which hold full routing-table snapshots.
- `updates`: update dumps, which hold incremental updates.

The script fetches the list of collectors and the times
of each one's oldest and latest dumps
from the [RouteViews API](https://api.routeviews.org/).

## Requirements

The script requires bash 4.4+, curl, jq, and rsync 3.2.4+.

## Usage

```
routeviews.sh list
routeviews.sh copy  <ribs|updates> [collector]
routeviews.sh check <ribs|updates> [collector]
routeviews.sh mirror [collector]
```

### Setup

`DEST_BASE` names the local directory. Set it in the environment.
For example:

```
export DEST_BASE=/data/routeviews
```

The script never creates the directory. It exits with an error
instead of using a missing directory.

By default, `copy` and `mirror` only list the changes that rsync
would make. To let them make the changes, set `RSYNC_OPTS`
to an empty string:

```
export RSYNC_OPTS=""
```

### Commands

- `list` prints the collectors. It labels a collector as inactive
  when its latest dump is more than 60 days old or it has no dump.
- `copy` copies the dumps in one category using rsync.
- `check` reports gaps in the local copy of one category.
  It exits non-zero if a past month is missing or empty. It warns,
  without failing, if the current month is missing or has
  no recent file. A file is recent if it is newer than 24 hours
  before the collector's latest dump in the category.
- `mirror` copies the whole directory of each collector,
  active or inactive, with every month of data.

By default, `copy`, `check`, and `mirror` act on every collector
that `list` prints, except that `copy` and `check` skip each collector
with no dump in the category. A collector argument limits them
to that collector. They exit with an error if the argument names
a collector that they would not act on by default.

For each collector, `copy` and `check` skip any month
before its oldest dump in the category or after its latest one.

`copy` and `mirror` skip hidden files and directories,
such as the temporary files of an upload in progress.
`check` does not count them.

### Months

By default, `copy` and `check` cover the previous and current months.
These environment variables change that window:

- `LOOKBACK_MONTHS` (default: 1): the oldest month, counted back
  from the current month in UTC.
- `LOOKBACK_END_MONTHS` (default: 0): the newest month, counted
  the same way.

For example, to copy `ribs` from 6 through 3 months ago:

```
LOOKBACK_MONTHS=6 LOOKBACK_END_MONTHS=3 routeviews.sh copy ribs
```

### rsync Options

The environment variable `RSYNC_OPTS` holds extra options that `copy`
and `mirror` pass to rsync. The script splits the value on whitespace,
so an option cannot contain whitespace, even in quotes.

If `RSYNC_OPTS` is unset, it defaults to `--dry-run`. Any value,
even an empty one, replaces the default. To preview a transfer
with other options, include `--dry-run` among them.

### Ownership and Modes

`copy` and `mirror` set the owner, group, and mode of every file
and directory that they copy, even if it is already up to date.
Directories get mode 0755, and files get 0644.

The owner and group default to the UID and primary GID of the user
who runs the script, so the script does not need root. To choose others,
set the environment variables `DEST_UID` and `DEST_GID`. Only root
can choose another owner, or a group that this user is not in.
For example, as root:

```
DEST_UID=10940 DEST_GID=10940 routeviews.sh copy ribs
```

## Development

The `dev` dependency group in `pyproject.toml` lists
[pre-commit](https://pre-commit.com/), which runs the checks
in `.pre-commit-config.yaml`.

`uv.lock` pins every package in the group by hash.
`uv sync` and the [Pre-commit workflow](.github/workflows/pre-commit.yml)
install the group from it. The workflow fails if `uv.lock`
does not match `pyproject.toml`.

### Installing the pre-commit Hook

Use [uv](https://docs.astral.sh/uv/) to install the `dev` group
into `.venv` and then the Git hook:

```
uv sync
uv run pre-commit install
```

The hook runs pre-commit from `.venv`, so it works
without activating `.venv`.

After a change to `uv.lock`, such as one from a merged Dependabot PR,
run `uv sync` again to update `.venv`.

### Updating the `dev` Group

Per `exclude-newer` in `pyproject.toml`, uv ignores any release
published in the last 7 days.

Each week, Dependabot opens a PR that updates the group, if any package
in it has a newer release. Per `cooldown` in `.github/dependabot.yml`,
Dependabot also ignores any release published in the last 7 days.
