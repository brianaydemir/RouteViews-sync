# RouteViews Sync Reference

This document describes in full the commands of `routeviews.sh`
and the environment variables that it reads.
[README.md](../README.md) gives an overview of the script and the steps
to set it up.

## Environment Variables

| Variable              | Default           | Purpose               |
| --------------------- | ----------------- | --------------------- |
| `DEST_BASE`           | None              | Local directory       |
| `RSYNC_OPTS`          | `--dry-run`       | Extra rsync options   |
| `LOOKBACK_MONTHS`     | `1`               | Oldest month to cover |
| `LOOKBACK_END_MONTHS` | `0`               | Newest month to cover |
| `DEST_UID`            | Output of `id -u` | Owner of each copy    |
| `DEST_GID`            | Output of `id -g` | Group of each copy    |

## Commands

- `list` prints the collectors. It labels a collector as inactive
  when its latest dump is more than 60 days old or it has no dump.
- `copy` copies the dumps in one category using rsync.
- `check` inspects the local copy of one category, month by month.
  It exits non-zero if a past month is missing or empty. It warns,
  without failing, if the current month is missing or has
  no recent file. A file is recent if it is newer than 24 hours
  before the collector's latest dump in the category.
  `check` does not look for individual missing dumps, so a past month
  passes if it holds at least one file.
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

## Months

By default, `copy` and `check` cover the previous and current months.
These environment variables change that window:

- `LOOKBACK_MONTHS` (default: 1): the oldest month, counted back
  from the current month in UTC.
- `LOOKBACK_END_MONTHS` (default: 0): the newest month, counted
  the same way.

For example, to copy `ribs` from 6 through 3 months ago:

```
RSYNC_OPTS="" LOOKBACK_MONTHS=6 LOOKBACK_END_MONTHS=3 routeviews.sh copy ribs
```

## rsync Options

The environment variable `RSYNC_OPTS` holds extra options that `copy`
and `mirror` pass to rsync. The script splits the value on whitespace,
so an option cannot contain whitespace, even in quotes.

If `RSYNC_OPTS` is unset, it defaults to `--dry-run`. Any value,
even an empty one, replaces the default. To set other options
and still only list the changes, include `--dry-run` among them.

## Ownership and Modes

`copy` and `mirror` set the owner, group, and mode of every file
and directory that they copy, even if it is already up to date.
Directories get mode 0755, and files get 0644.

The owner and group default to the UID and primary GID of the user
who runs the script, so the script does not need root. To choose others,
set the environment variables `DEST_UID` and `DEST_GID`. Only root
can choose another owner, or a group that this user is not in.
For example, as root:

```
RSYNC_OPTS="" DEST_UID=10940 DEST_GID=10940 routeviews.sh copy ribs
```
