# Dotnet Cut Tag

![Latest Release](https://img.shields.io/github/v/release/p6m-actions/dotnet-cut-tag?style=flat-square&label=Latest%20Release&color=blue)

## Description

A GitHub Action for cutting versioned tags for .NET projects. This action will:

1. Bump the version in `Directory.Build.props` based on the version level
2. Create a Git tag using the format "vMajor.Minor.Patch"
3. Push the new version and tag to the repository

This action is designed for .NET projects that use MSBuild's Directory.Build.props file with a `<VersionPrefix>` element for centralized version management.

## Usage

Add this action to your workflow after checking out your code:

```yaml
- name: Cut Tag
  uses: p6m-actions/dotnet-cut-tag@v1
  with:
    version-level: "patch" # Options: patch, minor, major
```

## Customer setup

This action pushes its version tag, and its version commit when it bumps `Directory.Build.props`, as the **P6M Ybor GitHub App** (`p6m-ybor[bot]`).
If the repository uses GitHub Rulesets that require pull requests or block direct pushes,
add the app as a bypass entity first, or the push is rejected:

- [Allow P6M Ybor Automation Through Rulesets](https://developer.p6m.dev/docs/setup/scm/github/p6m-ybor-ruleset-bypass)

The calling workflow also needs `id-token: write` so the action can exchange its OIDC token for the app credential.

## Inputs

| Input | Description | Required | Default |
|-------|-------------|----------|---------|
| `version-level` | Version level to bump (patch, minor, or major) | No | `patch` |
| `directory-build-props-path` | Path to Directory.Build.props file | No | `Directory.Build.props` |
| `commit-changes` | Whether to commit the version changes | No | `true` |
| `commit-message` | Custom commit message. Use `{version}` as placeholder | No | `Bump version to {version} [skip ci]` |
| `skip-push` | Skip pushing changes and tags (useful for testing) | No | `false` |

## Outputs

| Output | Description |
|--------|-------------|
| `version` | The new version number |
| `tag` | The new tag that was created |

## Examples

### Build and Release Workflow

```yaml
name: Build and Release

on:
  push:
    branches: [main]

permissions:
  contents: write
  id-token: write

jobs:
  build-and-release:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout
        uses: actions/checkout@v4
        with:
          fetch-depth: 0

      - name: Setup .NET
        uses: actions/setup-dotnet@v4
        with:
          dotnet-version: '8.0.x'

      - name: Build
        run: dotnet build

      - name: Test
        run: dotnet test

      - name: Cut Tag
        uses: p6m-actions/dotnet-cut-tag@v1
        with:
          version-level: "patch"
```

### Manual Release Workflow

```yaml
name: Release New Version

on:
  workflow_dispatch:
    inputs:
      version-level:
        description: "Version level to bump"
        required: true
        type: choice
        options:
          - patch
          - minor
          - major
        default: patch

permissions:
  contents: write
  id-token: write

jobs:
  release:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout
        uses: actions/checkout@v4
        with:
          fetch-depth: 0

      - name: Cut Tag
        id: cut-tag
        uses: p6m-actions/dotnet-cut-tag@v1
        with:
          version-level: ${{ inputs.version-level }}

      - name: Output Results
        run: |
          echo "New version: ${{ steps.cut-tag.outputs.version }}"
          echo "Created tag: ${{ steps.cut-tag.outputs.tag }}"
```

### Custom Directory.Build.props Path

```yaml
- name: Cut Tag
  uses: p6m-actions/dotnet-cut-tag@v1
  with:
    version-level: "minor"
    directory-build-props-path: "src/Directory.Build.props"
```

### Custom Commit Message

```yaml
- name: Cut Tag
  uses: p6m-actions/dotnet-cut-tag@v1
  with:
    version-level: "patch"
    commit-message: "chore: release v{version}"
```

### Testing Without Push

```yaml
- name: Cut Tag (Test Mode)
  uses: p6m-actions/dotnet-cut-tag@v1
  with:
    version-level: "minor"
    skip-push: true  # Won't push to remote
```

### Separate Version Update and Commit

```yaml
- name: Update Version Only
  uses: p6m-actions/dotnet-cut-tag@v1
  with:
    version-level: "major"
    commit-changes: false  # Only updates file, no commit

- name: Commit and Push Manually
  run: |
    git add .
    git commit -m "Custom commit workflow"
    git push
```

## Prerequisites

Your repository must have a `Directory.Build.props` file with a `<VersionPrefix>` element:

```xml
<?xml version="1.0"?>
<Project>
    <PropertyGroup>
        <VersionPrefix>1.0.0</VersionPrefix>
        <TargetFramework>net8.0</TargetFramework>
        <!-- other properties -->
    </PropertyGroup>
</Project>
```

## How It Works

1. **Version Extraction**: The action parses the current version from the `<VersionPrefix>` element in Directory.Build.props
2. **Version Bumping**: Based on the `version-level` input:
   - `patch`: Increments the patch version (1.0.0 → 1.0.1)
   - `minor`: Increments the minor version and resets patch (1.0.1 → 1.1.0)
   - `major`: Increments the major version and resets minor and patch (1.1.0 → 2.0.0)
3. **File Update**: Updates the Directory.Build.props file with the new version
4. **Git Operations**: 
   - Commits the version change (if `commit-changes` is true)
   - Creates a new tag (e.g., `v1.0.1`)
5. **Push**: Pushes both the commit and tag to the repository (unless `skip-push` is true)

### Versions that are already tagged

The action never creates a tag that already exists on the remote. If `Directory.Build.props` has fallen behind the tags (a lost bump, a revert), it moves forward to the first untagged patch version. It stops with an error after 50 tagged versions in a row.

### Rejected pushes

A push can be rejected when another merge lands while the workflow runs, or when GitHub has a transient error. The action tries up to 3 times:

- **Commit rejected:** it resets to the branch's current tip, recomputes the version there, and commits and tags again. The tag always marks a commit that is on the branch. Later steps that build from the working tree build that commit.
- **Commit pushed, tag rejected:** it retries the tag push only, so no extra bump commit is made.

If every attempt fails, the run fails without leaving a tag. Re-running the workflow is safe.

### Runs that are not on a branch

The bump commit is pushed to the checked-out branch. On a detached checkout, it goes to the branch the workflow ran on (`GITHUB_REF` is `refs/heads/<branch>`). A run on a pull request or a tag has no branch to push to, so the action stops with an error before bumping anything. Set `skip-push: true` to tag locally in those runs.

## Design

The action's behavior is specified in two design documents:

- [Versioning](docs/design/versioning.md): where the version comes from, how it's bumped, and how
  tags that already exist are skipped.
- [Publishing](docs/design/publishing.md): which branch the release is pushed to, and how rejected
  pushes are retried.

The sections in [How It Works](#how-it-works) summarize them. Where the two disagree, the design
documents are the specification.

## Development

The action's logic is `scripts/cut-tag.sh`. Its proofs in `proofs/` run it against local bare
repositories with [Prova](https://github.com/prova-rs/prova), so nothing reaches GitHub.

Each normative statement in the design documents carries a `<!-- claim: id -->` anchor, and each
proof names the claims it proves with `covers`. The design documents are declared as Prova's spec
source in `.prova/prova.toml`, which links the documents, the claims, and the proofs into one chain.

From the repository root, use the following commands:

- Run the proofs: `prova`
- List claims that no proof covers: `prova owed`
- List proofs that no claim backs: `prova specs backfill`

When you change the action's behavior, update the design document first, then the proof that
covers the claim, then the script. The `Proofs` workflow runs the proofs on every pull request.
