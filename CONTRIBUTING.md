# Development

The `dev` dependency group in `pyproject.toml` lists
[pre-commit](https://pre-commit.com/), which runs the checks
in `.pre-commit-config.yaml`.

`uv.lock` pins every package in the group by hash.
`uv sync` and the [Pre-commit workflow](.github/workflows/pre-commit.yml)
install the group from it. The workflow fails if `uv.lock`
does not match `pyproject.toml`.

## Installing the pre-commit Hook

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

## Updating the `dev` Group

Per `exclude-newer` in `pyproject.toml`, uv ignores any release
published in the last 7 days.

Each week, Dependabot opens a PR that updates the group, if any package
in it has a newer release. Per `cooldown` in `.github/dependabot.yml`,
these PRs also exclude any release published in the last 7 days.
