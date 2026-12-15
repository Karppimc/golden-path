# golden-path

A Claude Code plugin that gives every repo in my homelab platform the same rules, the same skills and the same way of working, so the result no longer depends on who wrote the prompt.

It is the "paved road" of an Internal Developer Platform, applied to AI-assisted development: install once per person, nothing to copy into each repo.

Used by [homelab-platform](https://github.com/karppimc/homelab-platform) (Proxmox, Terraform, Ansible, k3s).

**17 skills · 1 rules file, loaded every session · 2 commands to install · 0 files you must add per repo**

## Why

| Problem | Fix |
|---|---|
| A `CLAUDE.md` copied into every repo drifts apart | One rules file, loaded at session start by a hook |
| Create the PR, link the issue, request a reviewer, move the card — by hand, every time | Skills that run the procedure |
| Every person gets a different Claude | Everyone installs the same versioned plugin |

## Install

You need the `claude` CLI, and `gh` and `jq` for the skills:

```bash
curl -fsSL https://claude.ai/install.sh | bash   # Claude Code CLI
gh auth login --web -s project                    # project scope: skills move board cards
```

Then, in a terminal:

```bash
claude plugin marketplace add karppimc/golden-path
claude plugin install golden-path@golden-path
```

Start a new Claude Code session afterwards; plugins load at session start.

**VS Code:** the extension has no `/plugin` command ("/plugin isn't available in this environment"). Install with the two commands above in the terminal of the same machine (in WSL, the WSL terminal). The extension and the CLI share `~/.claude`, so the plugin shows up in the extension's next session; type `/golden-path:` to see the skills.

Or let a repo suggest it: add this to the repo's `.claude/settings.json` and anyone who opens it in Claude Code is asked to install the plugin.

```json
{
  "extraKnownMarketplaces": {
    "golden-path": {
      "source": { "source": "github", "repo": "karppimc/golden-path" }
    }
  },
  "enabledPlugins": {
    "golden-path@golden-path": true
  }
}
```

To turn it off in a single repo, set `"golden-path@golden-path": false` in that repo's settings.

## Updating

A change reaches people only when `version` in `plugin.json` goes up; CI makes sure every plugin change bumps it. The plugin can be installed more than once, and each install updates separately:

- **user scope**, from `claude plugin install`: used in every repo.
- **project scope**, one per repo whose `.claude/settings.json` enables the plugin (`init-repo-claude` adds that file).

`claude plugin update` without `--scope` only updates the install it detects from the current folder. To get the latest version everywhere:

```bash
claude plugin marketplace update golden-path
claude plugin update golden-path@golden-path --scope user
# in each repo that enables the plugin in .claude/settings.json:
(cd ~/homelab-platform && claude plugin update golden-path@golden-path --scope project)
claude plugin list        # every install and its version
```

Keep all installs on the same version, then start a new session. Auto-update can be turned on per marketplace from the `/plugin` menu of the terminal CLI.

You don't have to remember to look: at session start in our repos, the rules hook checks the latest version on `main` and shows one line when it is newer than the one running, with the commands above. The lookup runs at most once a day (cached in the plugin's data folder, 3 s timeout) and stays silent offline or when it fails; the rules load either way. `GOLDEN_PATH_UPDATE_CHECK=off` in Claude Code's environment turns it off.

## Skills

| Skill | What it does |
|---|---|
| `/golden-path:pick-issue` | Reads the issue's spec, warns about open dependencies, assigns it, creates the branch, moves the card to In Progress and plans the work against the standards |
| `/golden-path:plan-feature` | For larger issues: research the issue, code and standards, agree a plan (posted on the issue), turn it into a todo list, implement and review |
| `/golden-path:write-adr` | Records a decision as a numbered record in `docs/adr/` (context, options considered, decision, consequences, sources), supersedes older records and keeps the index in step; never invents reasons |
| `/golden-path:scaffold-terraform-module` | Creates a module skeleton (`main`, `variables`, `outputs`, `versions`, README) with versions pinned like the repo's and an example validation; passes `review-terraform` as created |
| `/golden-path:scaffold-kyverno-policy` | Creates a Kyverno validating policy with its tests in the repo's own pattern (API, folders, excluded namespaces): starts in Audit, good, bad and excluded test resources, passes `kyverno test` as created |
| `/golden-path:review-terraform` | Runs fmt, validate and tflint, reviews the branch against the Terraform standard and gives a verdict with findings |
| `/golden-path:review-ansible` | Runs ansible-lint, yamllint and syntax-check (collections in a temp dir, no host contacted), reviews the branch against the Ansible standard and gives a verdict with findings |
| `/golden-path:review-kubernetes` | Renders Kustomize, runs kubeconform with CRD schemas, checks image pins and the repo's own Kyverno policies, `kubectl diff` only on a yes; reviews against the Kubernetes standard and gives a verdict with findings |
| `/golden-path:create-pr` | Opens the PR with the standard title and body, links the issue (`Closes #n`), records changes made by hand outside Git, checks a CODEOWNERS reviewer was requested and moves the issue's card to Review. In part mode, for an earlier PR of an issue split into parts, it uses `Refs #n` and leaves the card in In Progress |
| `/golden-path:review-comments` | Works through the PR's review: fixes what is asked in new commits, answers questions, explains disagreements, replies per thread and resolves the ones it fixed |
| `/golden-path:cleanup-merged-branch` | Checks the PR merged with nothing left behind, deletes the branch locally and on origin, updates `main`, closes the issue and moves the card to Done; after an earlier part of a split issue it leaves the issue open and the card where it is. Asks before deleting only when something could be lost: the branch differs from the merged PR's head, locally or on origin, or the tree has uncommitted changes |
| `/golden-path:setup-branch-policy` | Creates or repairs the `main` ruleset and merge settings from `branching.md`: PR, approvals (0 in a solo repo), CI, squash only, auto-merge allowed. Shows the plan, applies on a yes |
| `/golden-path:audit-repo` | Read-only check of one repo or every repo on the board against the baseline (files, labels, CI, ruleset, pinned versions, PRs and cards) and of stale plugin installs; names the skill that fixes each gap |
| `/golden-path:init-repo-claude` | Onboards a repo: short CLAUDE.md, CODEOWNERS, `.claude/settings.json` that suggests the plugin, `.gitignore` for the stack, labels, board link and branch policy. Only adds what is missing |
| `/golden-path:scaffold-ci-workflow` | Generates the `validate` workflow for the repo's stacks (Terraform, Ansible, Kubernetes and Kyverno tests, yamllint, shellcheck) plus a gitleaks secret scan, with pinned versions and one aggregating check for the ruleset; never overwrites an existing workflow |
| `/golden-path:update-golden-path` | For changes to this plugin: checks the version bump (patch, minor, major), keeps the README skills table, count and rules budget in sync, and runs what CI runs locally |
| `/golden-path:create-skill` | Adds a new skill in the house style: skeleton, deterministic work in a script, checked by the skill linter (name, intact description with triggers, numbered steps, report), then version bump and README row |

Claude can also pick a skill by itself when the task matches.

The usual flow for one issue: `init-repo-claude` (once per repo) → `pick-issue` (`plan-feature` for larger issues) → `review-terraform` / `review-ansible` / `review-kubernetes` → `create-pr` → the owner reviews (`review-comments` handles the feedback) and merges → `cleanup-merged-branch`. The card moves Todo → In Progress → Review → Done on its own. An issue that `plan-feature` splits into parts goes through `create-pr` and cleanup once per part; only the last part closes it.

## How it fits together

```
golden-path/
├── .claude-plugin/marketplace.json      # this repo is also the marketplace
└── plugins/golden-path/
    ├── .claude-plugin/plugin.json       # name + version
    ├── hooks/
    │   ├── hooks.json                   # SessionStart and PreToolUse hooks
    │   ├── load-rules.sh                # prints rules.md + plugin path, only in karppimc repos
    │   ├── check-version.sh             # one line when a newer plugin version is out
    │   ├── safety-check.sh              # asks before Bash commands that change live infrastructure
    │   ├── secret-guard.sh              # asks before Bash commands that print secret values
    │   ├── command-split.sh             # splits a command line into pipelines, for both Bash hooks
    │   ├── owned-repo.sh                # the karppimc-repo check the hooks share
    │   └── tests/                       # hook tests (safety and secret fixtures, version check), run in CI
    ├── skills/                          # one folder per procedure
    ├── scripts/
    │   ├── board-move.sh                # moves an issue's card, shared by the skills
    │   ├── install-ci-tools.sh          # installs the tool versions a repo's CI pins
    │   └── vault-key-check.sh           # checks a vault key's shape without printing it
    └── references/
        ├── rules.md                     # ~350 words, read every session
        ├── branching.md
        ├── board.md
        └── coding-standards/            # general, terraform, ansible, kubernetes
```

1. **Rules** — plugins can't ship a `CLAUDE.md`, so a small SessionStart hook hands Claude the rules. It checks the git remote and stays silent outside repos owned by `karppimc`, matched case-insensitively (override with `GOLDEN_PATH_OWNERS=owner1,owner2`). The same hook tells you when a newer plugin version is out (see Updating).
2. **Safety hook** — the rule "no apply without a yes" also holds when the model forgets it. Before a Bash command that changes live infrastructure (`terraform apply`/`destroy`, `ansible-playbook` without `--check`, `ansible` ad-hoc runs with a module that can change a host, `kubectl apply`/`delete`/`drain`/..., `helm install`/`upgrade`/..., `qm`/`pct destroy`/`migrate`/..., `pvesh set`/`create`/`delete`), a PreToolUse hook makes Claude Code ask you. Read-only forms (`plan`, `--check --diff`, `kubectl get`/`diff`, `--dry-run`) pass silently. Same repo check as the rules hook; `GOLDEN_PATH_SAFETY_HOOK=off` in Claude Code's environment turns it off for a session. A command hidden in a script (`./deploy.sh`) isn't seen, so the rule still applies.
3. **Secret guard** — before a Bash command that would print secret values into the session (`ansible-vault view`/`decrypt`, `cat` of a vault password file or private key, `kubectl get secret -o yaml`/`json`/`jsonpath`, `base64 -d` of a Secret's data), a PreToolUse hook asks you and names a safe alternative: `scripts/vault-key-check.sh` for vault keys, `kubectl describe secret` for Secrets. A pipe that ends in a count or a check (`wc`, `grep -c`/`-q`, a checksum, `>/dev/null`) passes. Same repo check; `GOLDEN_PATH_SECRET_GUARD=off` turns it off for a session.
4. **The repo's own `CLAUDE.md`** — short, only what is unique to that repo.
5. **Skills** — Claude always knows which exist and reads the full instructions only when it uses one.
6. **References** — standards and process docs. Skills read them, and so does Claude when needed. Rules stay short; details are on demand.

## Lessons built in

- **No version bump, no update.** Installed plugins only update when `version` in `plugin.json` goes up. CI fails a PR that changes the plugin without bumping it.
- **Short rules, details on demand.** Everything Claude reads every session costs context, so `rules.md` stays around 350 words.
- **Claude does the work, a human owns the result.** Every PR needs an approval from someone who didn't write it. In a repo with one maintainer, that person reviews the PR and their merge is the approval. Claude never merges. Nothing is applied to the cluster without an explicit yes.

## Decisions

Why things are the way they are is recorded in [docs/adr/](docs/adr/README.md), one short record per decision.

## Developing

```bash
claude plugin validate .
claude plugin validate ./plugins/golden-path
claude --plugin-dir ./plugins/golden-path   # try local changes without installing
```

Remember to bump `version` in `plugins/golden-path/.claude-plugin/plugin.json` (semver) in every PR that changes the plugin.

## License

MIT
