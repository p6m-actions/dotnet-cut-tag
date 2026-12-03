# Versioning

This document describes how `dotnet-cut-tag` decides the version it releases and what it records
locally before anything is pushed. For how the release reaches the remote, see
[Publishing](publishing.md).

Each normative statement carries a `<!-- claim: id -->` anchor. A proof in
`proofs/cut_tag.prova.lua` names the claims it discharges with `covers`, and `prova owed` lists any
claim that no proof covers.

## Where the version comes from

The action reads the current version from one of two places, and the place it reads decides its
mode.

<!-- claim: props-is-the-version -->
When `Directory.Build.props` exists at `directory-build-props-path`, its `VersionPrefix` is the last
released version. The action writes the bumped version back to that file.

<!-- claim: tag-driven-mode -->
When the file doesn't exist, the latest tag of the form `vMAJOR.MINOR.PATCH` is the version, and
the action commits nothing. Tags with any other shape, such as `v2.10.0-rc1`, are ignored. With no
matching tag, the version starts from `0.0.0`.

This tag-driven mode exists for repositories retrofitted onto the action, which have no
`Directory.Build.props` to add.

## The bump

<!-- claim: bump-level -->
The `version-level` input selects the bump. `patch` increments the patch number. `minor`
increments the minor number and resets the patch number to zero. `major` increments the major
number and resets the minor and patch numbers to zero.

<!-- claim: invalid-level-refused -->
Any other `version-level` is refused before the action changes or pushes anything.

## Versions that are already tagged

The version file can fall behind the tags, for example after a lost bump commit or a revert. A
concurrent release can also take the next version first.

<!-- claim: never-reuse-a-tag -->
The action never releases a version whose tag already exists on the remote. It moves forward to the
first patch version that is untagged.

<!-- claim: skip-limit -->
After 50 tagged versions in a row, the action stops with an error and changes nothing on the
remote. A gap that large means `VersionPrefix` needs to be set by hand.

<!-- claim: unknown-is-not-free -->
If the remote can't be asked whether a tag exists, the action stops before it bumps anything. A
failed lookup is never read as "this version is free."

## The commit and the tag

<!-- claim: bump-commit -->
When `commit-changes` is `true`, the action commits the bumped `Directory.Build.props` with
`commit-message`, replacing `{version}` with the new version.

<!-- claim: tag-marks-release -->
The release tag is `v` followed by the version, as an annotated tag on the commit that holds the
release: the bump commit, or the checked-out commit when no bump commit is made.

<!-- claim: commit-changes-off -->
When `commit-changes` is `false`, the bumped file stays uncommitted in the working tree and the tag
marks the checked-out commit.
