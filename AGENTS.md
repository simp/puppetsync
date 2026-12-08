# AGENTS.md

This file provides guidance to AI agents when working with code in this repository.

## What this repo is

puppetsync is a Puppet Bolt project that enforces a baseline of files (Gemfiles, CI workflows, lint configs, etc.) across the SIMP organization's GitHub repos. It clones each repo in a "repolist", applies a Puppet role to its working tree, commits the changes, and automates the change-management workflow: Jira subtasks, GitHub forks, pushes, and pull requests — with separate plans to approve and merge those PRs.

Files it pushes into other repos are stamped `THIS FILE IS MANAGED BY PUPPETSYNC`. Fixes to such files belong here (in the profile files/templates), never in the downstream repo.

## Commands

Bolt must be installed from an OS package (not the RubyGem); everything runs against `/opt/puppetlabs/bolt/bin`.

```sh
./Rakefile install        # Install gem deps (gem.deps.rb → .gems/) and Bolt modules (bolt-project.yaml)
bolt plan show            # Verify the puppetsync:: plans are loadable
rake -f Rakefile -T       # See all rake tasks (data file inspection, strings docs, clean/clobber)
rake -f Rakefile data:files   # Show which config/repolist the latest.yaml symlinks point at

# Main workflow (requires GITHUB_API_TOKEN)
bolt plan run puppetsync config=CONFIG_NAME repolist=REPOLIST_NAME
bolt plan run puppetsync::approve_github_prs
bolt plan run puppetsync::merge_github_prs

# Dry-run style inspection: list the pipeline stages a config will run
bolt plan run puppetsync options='{"list_pipeline_stages": true}' config=... repolist=...
```

- `config=` / `repolist=` name YAML files in `data/sync/configs/` and `data/sync/repolists/`; both default to the `latest.yaml` symlink in each directory.
- Use `--log-level info` to watch progress (the `apply()` step can look hung otherwise).
- Required environment variables and their purposes are documented in README.md ("Environment variables").
- Unit tests: `rspec` from the repo root (plain rspec; no bundle needed). The specs in `spec/` run the Bolt tasks as standalone scripts and sanity-check the Hiera data. Plan logic is unit-tested with BoltSpec under Bolt's Ruby: `GEM_HOME=.gems /opt/puppetlabs/bolt/bin/ruby .gems/bin/rspec -O /dev/null spec/plans` (excluded from the plain `rspec` run via `.rspec`; conventions in `spec/plans/plan_spec_helper.rb`). CI (`.github/workflows/ci.yml`) also validates Puppet syntax, smoke-tests plan loading, and runs e2e/contract scripts from `scripts/`. End-to-end validation is still running a plan against a test repolist (e.g. the `*_test.yaml` repolists).

## Architecture

Three layers, all data-driven via Hiera (`hiera.yaml` defines two separate hierarchies):

1. **Orchestration — `dist/puppetsync/`** (the `puppetsync` Bolt module)
   - `plans/init.pp` is the main plan; `approve_github_prs.pp`, `merge_github_prs.pp`, and `release_pupmod.pp` are the workflow companions.
   - Plans run a sequence of **pipeline stages** per repo, in parallel across repos. Each stage is a task in `dist/puppetsync/tasks/` (Ruby, executed locally via Bolt's `local` transport — see `inventory.yaml`). A repo that fails a stage is held back while others continue; failures are summarized at the end.
   - Which stages run is controlled entirely by the config file's `puppetsync.plans.<plan>.stages` list — adding a new capability usually means writing a task here and listing it in a config.
   - `functions/` holds plan-support Puppet functions (target setup, fact seeding, result summarization).

2. **The baseline — `modules/role/` and `modules/profile/`**
   - One stage (`apply_puppet_role`) applies a `role::*` class to each cloned repo's working tree. The role is chosen per repo via Hiera's `classes` key, keyed off the `project_type` fact (see `data/project_types/*.yaml`).
   - `role::*` classes are thin lists of `profile::*` includes. Each profile manages a specific slice of the baseline (Gemfile, git files, GitHub Actions workflows, lint configs, ...), writing into `$::repo_path` via the `profile::managed_file` define. Files have two management strategies (Hiera-overridable `strategy` param per profile): `enforce` (content fully managed, the default) and `bootstrap` (complete file laid down only when missing — used for files whose values Renovate maintains in place, like the Gemfile).
   - Static file sources live in `modules/profile/files/`, templates in `modules/profile/templates/`. Dotfiles are stored with a leading underscore (`_gitignore` → `.gitignore`). Profiles use fallback lookup chains so a repo-specific override (`_gitignore.<repo_name>`, or `_github/workflows/<action>.<repo_name>.yml`) beats the generic file.

3. **Data — `data/`**
   - `data/sync/configs/*.yaml` — per-session config (`puppetsync::plan_config`): pipeline stages, Jira parent issue, commit message template, PR settings. See `examples/` and README.md for the full schema.
   - `data/sync/repolists/*.yaml` — per-session target list: either a dynamic `puppetsync::repos_source` (GitHub org + filters, resolved at run time) or a static `puppetsync::repos_config` (repo URLs and branches). `github-org.yaml` is the standard "include everything" list; the static `pupmods.yaml` and `pupmods__batch_*.yaml` lists predate it.
   - `data/repos/*.yaml`, `data/project_types/*.yaml` — per-repo and per-project-type Hiera data for the apply step (classification, profile parameters like which GHA workflows must be present/absent).
   - The two Hiera hierarchies are distinct: `plan_hierarchy` resolves plan-level lookups from config/repolist/batch names; the regular hierarchy resolves per-target data during `apply()` from facts (`project_type`, `module_metadata`).

## Typical workflow: one puppetsync PR per sync session

A change that should reach downstream repos ships as a puppetsync PR that is rolled out **from its own branch, before it merges**. `main` only ever holds changes whose downstream PRs have been reviewed.

1. **Open a puppetsync PR that includes the session's data.** Alongside any template, profile or task changes, add both:
   - a config, `data/sync/configs/YYYYMMDD-description.yaml` (copy a recent dated one): the pipeline stages, `git.feature_branch` (`puppetsync/YYYYMMDD-description`), the commit message that becomes each downstream PR's title and body, and `github.pr_user`, the account that submits the PRs. Its header comment says what the session changes and how to run it.
   - a repolist with the same name in `data/sync/repolists/`. Make it the standard "include everything" list: a copy of `github-org.yaml`. Narrow it only when the session really needs to, and explain why in its header.

   If the change needs new behavior, add or modify a task (one-off transformations) or a profile (persistent baseline files), and list any new stage in the config. Check which stages will run with `options='{"list_pipeline_stages": true}'`.
2. **Run the session from the PR's local branch**, not from `main`:

   ```sh
   bolt plan run puppetsync config=YYYYMMDD-description repolist=YYYYMMDD-description --log-level info
   ```

   This opens one PR per changed repo, from `pr_user`'s forks.
3. **Validate the PRs it created.** Check that every repo you expected got a PR (the plan's end-of-run summary; the inventory snapshot is in `data/sync/repolists/generated-<config>.yaml`), that each diff contains only the intended change, and that their CI passes.
4. **Iterate on the puppetsync PR, not the downstream PRs.** To fix something, change the puppetsync branch (templates, tasks, config) and rerun the same command. Each run resets every clone to its default branch and rebuilds the feature branch from there, then force-pushes it and updates the existing PR's title and body, so each PR always holds exactly what the current puppetsync branch produces. A repo that no longer has any change is skipped, so close its earlier PR by hand.
5. **Another team member reviews and approves** the downstream PRs and the puppetsync PR. They can approve and optionally merge the session's PRs in bulk with `bolt plan run puppetsync::approve_github_prs config=...` and `bolt plan run puppetsync::merge_github_prs config=...`, which find the PRs by the config's `feature_branch` and `pr_user`.
6. **Merge the puppetsync PR last**, only after its downstream PRs are approved (and merged, if they are being merged now).

The `latest.yaml` symlinks in `data/sync/configs/` and `data/sync/repolists/` are optional: they let you omit `config=`/`repolist=`, but naming the session explicitly is clearer.

Do **not** update `CHANGELOG.md`. It is frozen: there are no versioned releases to collect entries, and per-PR edits conflicted with every in-flight PR. Descriptive squash-merge PR titles are the changelog.

## Current context

- Repos cloned during a run land in `_repos/` (gitignored; `rake clobber` removes it).
- Renovate now handles dependency updates in downstream repos; puppetsync's remaining job is workflow templates and config files. GitLab CI support has been removed — GitHub Actions is the only CI target.
