# Releasing sonda-action

## Versions

The action follows semantic versioning, on its own schedule: a sonda
release doesn't need an action release, and an action release doesn't
change which sonda a workflow runs (that's the `version` input).

- **Patch** (1.0.1): a fix, with no change to inputs, outputs or behavior
  a workflow could depend on.
- **Minor** (1.1.0): a new input or output, a new runner platform, a
  new sonda release supported; everything that worked keeps working with
  the same inputs.
- **Major** (2.0.0): an input or output removed or renamed, a default
  changed, the minimum sonda version raised, a status code changed.

A change to what a workflow sees (the inputs, outputs, exit statuses, the
summary's structure) is in the changelog.

## Tags

Two kinds of tag, both on the same commits:

- **`v1.0.0`, `v1.0.1`, …**: one per release, never moved. A workflow that
  pins one gets that commit forever.
- **`v1`**: the current 1.x release. Moved to each new 1.x release by the
  `Release` workflow (`.github/workflows/release.yml`) when the release is
  published. A workflow with `@v1` gets every fix and addition, and
  nothing that breaks it.

A major release starts a new moving tag (`v2`) and leaves `v1` where it
is, so workflows on `@v1` are untouched until their owners move them.

## The process

1. **Check main.** The `Test` workflow is green, including the `action`
   job on all three runner platforms.
2. **Changelog.** Move the entries under "Unreleased" in `CHANGELOG.md` to
   a `## 1.0.0 - YYYY-MM-DD` heading. Commit.
3. **Tag and release.** From main:

   ```sh
   git tag -a v1.0.0 -m "sonda-action 1.0.0"
   git push origin v1.0.0
   gh release create v1.0.0 --title "sonda-action 1.0.0" --notes-file <(sed -n '/^## 1.0.0/,/^## /p' CHANGELOG.md | sed '1d;$d')
   ```

   Publishing the release runs the `Release` workflow, which moves `v1`
   to the same commit and pushes it (`git tag -f v1 v1.0.0^{}; git push -f
   origin v1`, done by the workflow so it's never forgotten). Check it
   ran: `git ls-remote origin v1` shows the release's commit.
4. **Marketplace.** The first release is listed on the GitHub Marketplace
   from the release page: edit the release and tick **Publish this Action
   to the GitHub Marketplace**. GitHub checks `action.yml` (a unique
   `name`, `description`, `branding`), and the repository needs a README
   and a license, which it has. Later releases are listed by themselves
   once the first is. Two-factor authentication on the account is
   required.

A pre-release (`v1.1.0-rc.1`, marked as such) doesn't move `v1`: the
workflow skips pre-releases.

## Moving `v1` by hand

If the workflow didn't run (a tag pushed without a release, say):

```sh
git fetch --tags
git tag -f -a v1 v1.0.1^{} -m "sonda-action v1, at v1.0.1"
git push -f origin refs/tags/v1
```

Only ever to a commit that is a published 1.x release.

## What a release must keep working

The promise behind `@v1`, checked by `.github/workflows/test.yml`'s
`action` job on every change:

- every documented input, with its default and meaning;
- every documented output;
- the job's status: 0 passed, 1 gate failed (when enforced), 2 scan error;
- the composite shape: no secrets needed, no `pull_request_target`, the
  SARIF upload skipped for forks;
- Linux (x86_64, arm64), macOS (Apple Silicon) and Windows (x86_64)
  GitHub-hosted runners;
- sonda releases from the stated minimum (0.4.0) up.

Third-party actions (`github/codeql-action/upload-sarif`) stay pinned to
a commit, updated by Dependabot's pull requests.
