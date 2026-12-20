# RouteViews Sync

`routeviews.sh` copies BGP data from the RouteViews archive
to a local directory and checks it for missing or empty months.

Each collector's data in the RouteViews archive is a series of dumps,
one file per dump. Each dump belongs to one of two categories:

- `ribs`: RIB dumps, which hold full routing-table snapshots.
- `updates`: update dumps, which hold incremental updates.

The script fetches the list of collectors and the times
of each one's oldest and latest dumps
from the [RouteViews API](https://api.routeviews.org/).

## Requirements

The script requires bash 4.4+, curl, jq, and rsync 3.2.4+.
It also requires the GNU or BSD versions of date and find.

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

- `list` prints the collectors.
- `copy` copies the dumps in one category using rsync.
- `check` inspects the local copy of one category, month by month.
  It exits non-zero if a past month is missing or empty.
- `mirror` copies the whole directory of each collector,
  with every month of data.

By default, `copy` and `check` cover only the previous
and current months. [Months](docs/reference.md#months) in the reference
describes how to choose others.

[docs/reference.md](docs/reference.md) describes each command
and environment variable in full.

## Development

[CONTRIBUTING.md](CONTRIBUTING.md) describes how to install
the development tools and keep them up to date.
