# Branching and pull requests

## Branches
- `main` is protected: no direct pushes, no force pushes, PR required.
- Feature work: `feature/<issue>-<short-slug>`, fixes: `fix/<issue>-<short-slug>`, chores: `chore/<short-slug>`.
- Branch from a freshly fetched `origin/main`. Unset the upstream to `main` so a plain `git push` can't reach it.
- Delete the branch after merge (`/golden-path:cleanup-merged-branch`).

## Commits
- Conventional Commits: `feat:`, `fix:`, `chore:`, `docs:`, `refactor:`, `ci:`.
- Subject in imperative mood, max 72 characters. Reference the issue in the body.

## Pull requests
- Title: `<type>: <summary> (#<issue>)`.
- Body sections: Summary, Changes, How it was tested (plan/lint output), Changes made outside Git (optional), Deliberate deviations, `Closes #<issue>`.
- Changes made outside Git: every step done by hand on a system (host, service, router, web UI) that goes with the PR: what, where, the commands and how it was verified. No secret values. Left out when there were none.
- An issue that ships in several PRs in order (a **Parts** list in its plan): every part but the last ends with `Part <k> of <m> of #<issue>` and `Refs #<issue>`, title suffix `(#<issue>, part <k>/<m>)`, and leaves the card in In Progress. The last part closes the issue. See `create-pr` part mode.
- Reviewers come from the repo's `CODEOWNERS`. If no one else is requested, ask for a reviewer by name.
- One approval from someone other than the author; new commits dismiss stale approvals.
- Solo repos: when CODEOWNERS lists only the owner, nobody else can approve. GitHub doesn't let an author approve their own PR, and Claude pushes as the owner's account. The owner reviews the PR on GitHub and merges it; the merge is the approval. When a second person joins, add them to CODEOWNERS and raise the ruleset back to 1 approval.
- All conversations resolved and CI green before merge. Squash merge.
- Auto-merge: the owner may turn it on for a PR (`gh pr merge <pr> --auto --squash`, or "Enable auto-merge"); GitHub then merges once CI and the rules pass. Like merging, it is the owner's action, never Claude's.

## GitHub ruleset for `main` (set by `setup-branch-policy`)
- One ruleset, `golden-path: main`, on the default branch, no bypass actors.
- Require a pull request, 1 approval (0 in a solo repo), dismiss stale reviews, require conversation resolution, squash merge only.
- Require status checks: the repo's lint/validate workflow.
- Block force pushes and deletions.
- Repo settings: squash merge only, delete head branches after merge, allow auto-merge.
