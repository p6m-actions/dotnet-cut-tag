# Publishing

This document describes how `dotnet-cut-tag` pushes a release to the remote: which branch it
pushes to, and what it does when a push is rejected. For how the version is chosen, see
[Versioning](versioning.md).

Each normative statement carries a `<!-- claim: id -->` anchor, discharged by the proofs in
`proofs/cut_tag.prova.lua`.

## Local-only runs

<!-- claim: skip-push-local -->
When `skip-push` is `true`, the action commits and tags locally and pushes nothing. It needs no
branch, so it also works on a pull request or a tag.

## The branch

The bump commit is pushed to a branch, so the action needs to know which one.

<!-- claim: branch-of-detached -->
On a checked-out branch, the action pushes to that branch. On a detached checkout, it pushes to the
branch the workflow ran on, which `GITHUB_REF` names as `refs/heads/BRANCH`.

<!-- claim: no-branch-refused -->
When a bump commit would be pushed and there is no branch to push it to, the action stops before it
bumps anything. This covers a run on a pull request, a run on a tag, and a run with no `GITHUB_REF`.
No branch is created on the remote, and no tag is pushed.

Before this rule, a run on a pull request pushed the bump to a new branch named after its ref, such
as `6/merge`.

## Rejected pushes

A push is rejected when another merge lands on the branch while the workflow runs, or when the
server has a transient error.

<!-- claim: redo-from-tip -->
When the bump commit's push is rejected, the action resets to the branch's current tip, recomputes
the version there, and commits and tags again. The tag always marks a commit that is on the branch,
and that commit includes the merge that caused the rejection.

<!-- claim: tag-only-retry -->
When the bump commit was pushed and only the tag push failed, the action retries the tag push alone
and makes no second bump commit.

<!-- claim: one-bump-per-release -->
A release puts exactly one bump commit on the branch, however many attempts it takes.

<!-- claim: retry-from-unbumped-file -->
When `commit-changes` is `false`, a retry starts from `Directory.Build.props` as it was before the
failed attempt, so the retry releases the same next version instead of skipping one.

<!-- claim: bounded-attempts -->
The action makes at most three attempts. If every attempt fails, the run fails and leaves no release
tag on the remote. Re-running the workflow is safe, because the version is recomputed from the
branch's tip.

A reset after a rejected push discards changes that earlier steps in the job made to tracked files.
This happens only after a rejected push of the bump commit.
