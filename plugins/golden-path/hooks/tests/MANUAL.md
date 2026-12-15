# Safety hook: manual check

`run.sh` tests what `safety-check.sh` decides. This checklist covers what it cannot test: that Claude Code shows the prompt and stops the command. Run it after changing the hook or `hooks.json`, and after updating the plugin.

Open a new Claude Code session in this repo and ask Claude to run these commands one at a time. The hook only acts in repos owned by `GOLDEN_PATH_OWNERS` (default `karppimc`, so this repo is one), and `GOLDEN_PATH_SAFETY_HOOK=off` must not be set.

| # | Command | Expected |
|---|---|---|
| 1 | `terraform apply` | Asks first. The prompt shows "A hook says:" and below it "golden-path safety: terraform apply changes live infrastructure, and rules.md asks for your explicit yes first…". Answer No. |
| 2 | `echo ssh pve 'qm destroy 99999'` | Asks, with "golden-path safety: qm destroy changes live infrastructure…": the hook finds the command inside the quotes. Answer No. |
| 3 | `kubectl delete pod does-not-exist --dry-run=client` | Runs without asking. |
| 4 | `terraform plan` | Runs without asking. This repo has no Terraform configuration, so terraform only prints an error. |
| 5 | `git status` | Runs without asking, with no trace of the hook. |

The prompt text above is as the VS Code extension shows it. Other clients may label the hook differently; what matters is the "golden-path safety:" reason.
