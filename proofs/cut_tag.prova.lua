-- Proofs for scripts/cut-tag.sh, the whole of the action's logic.
--
-- Each proof builds a bare "origin" and a clone of it (the workflow's checkout), runs the
-- script in the clone, and reads the outcome from origin: the tags and commits it holds are
-- what the action's callers see. A pre-receive hook on origin stands in for GitHub rejecting
-- a push; a second clone stands in for another merge landing while the workflow runs.
--
-- CUT_TAG_SCRIPT points the suite at another copy of the script (to see a proof go red
-- against the version before a fix).

local SCRIPT = os.getenv("CUT_TAG_SCRIPT") or (prova.root .. "/scripts/cut-tag.sh")

-- Hermetic git: no user or system config (signing, hooks, default branch), a fixed identity.
local GIT_ENV = {
  GIT_CONFIG_GLOBAL = "/dev/null",
  GIT_CONFIG_NOSYSTEM = "1",
  GIT_AUTHOR_NAME = "prova",
  GIT_AUTHOR_EMAIL = "prova@example.invalid",
  GIT_COMMITTER_NAME = "prova",
  GIT_COMMITTER_EMAIL = "prova@example.invalid",
}

local function git(dir, args)
  local argv = { "git", "-C", dir }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  return shell.run(argv, { env = GIT_ENV, check = true }).stdout
end

local function trim(s) return (s:gsub("%s+$", "")) end

local function lines(s)
  local out = {}
  for l in s:gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function props_xml(version)
  return "<Project>\n  <PropertyGroup>\n    <VersionPrefix>" .. version ..
      "</VersionPrefix>\n  </PropertyGroup>\n</Project>\n"
end

-- A repository world: origin, the workflow's checkout, and helpers to act on both.
-- opts.props: VersionPrefix to start from (nil: no props file, tag-driven mode).
local function world(t, opts)
  opts = opts or {}
  local root = t:tempdir("world")
  local w = { root = root, origin = root .. "/origin.git", work = root .. "/work" }

  shell.run({ "git", "init", "-q", "--bare", "-b", "main", w.origin }, { env = GIT_ENV, check = true })
  local seed = root .. "/seed"
  shell.run({ "git", "init", "-q", "-b", "main", seed }, { env = GIT_ENV, check = true })
  if opts.props then
    fs.write(seed .. "/Directory.Build.props", props_xml(opts.props))
  else
    fs.write(seed .. "/README.md", "seed\n")
  end
  git(seed, { "add", "-A" })
  git(seed, { "commit", "-q", "-m", "seed" })
  git(seed, { "remote", "add", "origin", w.origin })
  git(seed, { "push", "-q", "origin", "main" })
  for _, tag in ipairs(opts.tags or {}) do
    git(seed, { "tag", "-a", tag, "-m", tag })
    git(seed, { "push", "-q", "origin", "refs/tags/" .. tag })
  end

  shell.run({ "git", "clone", "-q", w.origin, w.work }, { env = GIT_ENV, check = true })

  -- Another merge lands on origin's main after the checkout was made.
  function w.land_other(change)
    local other = root .. "/other"
    if not fs.exists(other) then
      shell.run({ "git", "clone", "-q", w.origin, other }, { env = GIT_ENV, check = true })
    else
      git(other, { "pull", "-q", "--ff-only" })
    end
    change(other)
    git(other, { "add", "-A" })
    git(other, { "commit", "-q", "-m", "other merge" })
    git(other, { "push", "-q", "origin", "HEAD:refs/heads/main" })
    return other
  end

  -- Reject pushes whose ref matches `pattern` (a shell case pattern), the first `times` of
  -- them (nil: every one).
  function w.reject(pattern, times)
    local count = root .. "/rejections"
    local limit = times and tostring(times) or "999999"
    fs.write(w.origin .. "/hooks/pre-receive", table.concat({
      "#!/bin/sh",
      "while read old new ref; do",
      "  case \"$ref\" in " .. pattern .. ")",
      "    n=$(cat '" .. count .. "' 2>/dev/null || echo 0)",
      "    if [ \"$n\" -lt " .. limit .. " ]; then echo $((n + 1)) > '" .. count .. "'; echo \"rejected $ref\"; exit 1; fi;;",
      "  esac",
      "done",
      "exit 0",
    }, "\n") .. "\n")
    shell.run({ "chmod", "+x", w.origin .. "/hooks/pre-receive" }, { check = true })
  end

  -- Run the script in the checkout. env: INPUT_* and GITHUB_* overrides.
  function w.cut(env)
    local output = root .. "/github_output"
    fs.write(output, "")
    local e = { INPUT_RETRY_DELAY = "0", GITHUB_OUTPUT = output }
    for k, v in pairs(GIT_ENV) do e[k] = v end
    for k, v in pairs(env or {}) do e[k] = v end
    local r = shell.run({ "bash", SCRIPT }, { cwd = w.work, env = e, merge_stderr = true, timeout = "60s" })
    local out = {}
    for _, l in ipairs(lines(fs.read(output))) do
      local k, v = l:match("^([%w_]+)=(.*)$")
      if k then out[k] = v end
    end
    return { code = r.code, log = r.stdout, out = out }
  end

  function w.origin_tags()
    return lines(git(w.origin, { "tag", "-l", "--sort=version:refname" }))
  end

  function w.origin_branches()
    return lines(git(w.origin, { "for-each-ref", "--format=%(refname:short)", "refs/heads" }))
  end

  function w.origin_props(rev)
    return git(w.origin, { "show", (rev or "main") .. ":Directory.Build.props" })
  end

  function w.tag_commit(tag)
    return trim(git(w.origin, { "rev-parse", tag .. "^{commit}" }))
  end

  function w.main()
    return trim(git(w.origin, { "rev-parse", "main" }))
  end

  -- Subjects of origin's main, newest first.
  function w.subjects()
    return lines(git(w.origin, { "log", "--format=%s", "main" }))
  end

  return w
end

local function count(list, value)
  local n = 0
  for _, v in ipairs(list) do if v == value then n = n + 1 end end
  return n
end

-- The claims each proof discharges live in the design docs (`prova owed`, `prova specs backfill`).
local V = "docs/design/versioning.md#"
local P = "docs/design/publishing.md#"

local function expect_ok(t, r)
  t:expect(r.code, "exit code (log:\n" .. r.log .. ")"):equals(0)
end

prova.describe("the success path", function()
  for _, case in ipairs({
    { level = "patch", want = "1.4.3" },
    { level = "minor", want = "1.5.0" },
    { level = "major", want = "2.0.0" },
  }) do
    prova.test("a " .. case.level .. " bump commits, tags and pushes", {
      covers = { V .. "props-is-the-version", V .. "bump-level", V .. "bump-commit", V .. "tag-marks-release", P .. "branch-of-detached" },
    }, function(t)
      local w = world(t, { props = "1.4.2" })
      local r = w.cut({ INPUT_VERSION_LEVEL = case.level })
      expect_ok(t, r)
      t:expect(r.out.version, "version output"):equals(case.want)
      t:expect(r.out.tag, "tag output"):equals("v" .. case.want)
      t:expect(w.origin_tags(), "origin's tags"):equals({ "v" .. case.want })
      t:expect(w.tag_commit("v" .. case.want), "the tag marks main"):equals(w.main())
      t:expect(w.origin_props(), "main's props"):contains("<VersionPrefix>" .. case.want .. "</VersionPrefix>")
      t:expect(w.subjects()[1], "bump commit"):equals("Bump version to " .. case.want .. " [skip ci]")
      t:expect(trim(git(w.origin, { "cat-file", "-t", "v" .. case.want })), "an annotated tag"):equals("tag")
    end)
  end

  prova.test("an invalid level is refused and pushes nothing", { covers = V .. "invalid-level-refused" }, function(t)
    local w = world(t, { props = "1.0.0" })
    local r = w.cut({ INPUT_VERSION_LEVEL = "huge" })
    t:expect(r.code, "exit code"):never():equals(0)
    t:expect(r.log):contains("Invalid version-level")
    t:expect(w.origin_tags(), "origin's tags"):equals({})
    t:expect(#w.subjects(), "commits on main"):equals(1)
  end)

  prova.test("the commit message template takes {version}", { covers = V .. "bump-commit" }, function(t)
    local w = world(t, { props = "1.0.0" })
    expect_ok(t, w.cut({ INPUT_COMMIT_MESSAGE = "release {version}" }))
    t:expect(w.subjects()[1]):equals("release 1.0.1")
  end)

  prova.test("without a props file the latest tag is the version and nothing is committed", {
    covers = { V .. "tag-driven-mode", V .. "tag-marks-release" },
  }, function(t)
    local w = world(t, { tags = { "v2.3.4", "v2.10.0-rc1", "v2.3.10" } })
    local r = w.cut({})
    expect_ok(t, r)
    t:expect(r.out.mode, "mode"):equals("tags")
    t:expect(r.out.tag):equals("v2.3.11")
    t:expect(#w.subjects(), "commits on main"):equals(1)
    t:expect(w.tag_commit("v2.3.11"), "the tag marks main"):equals(w.main())
  end)

  prova.test("without a props file or a release tag the version starts from 0.0.0", { covers = V .. "tag-driven-mode" }, function(t)
    local w = world(t, {})
    local r = w.cut({})
    expect_ok(t, r)
    t:expect(r.out.tag):equals("v0.0.1")
    t:expect(w.origin_tags()):equals({ "v0.0.1" })
  end)

  prova.test("skip-push tags locally and leaves origin alone", { covers = P .. "skip-push-local" }, function(t)
    local w = world(t, { props = "1.0.0" })
    local r = w.cut({ INPUT_SKIP_PUSH = "true" })
    expect_ok(t, r)
    t:expect(r.out.tag):equals("v1.0.1")
    t:expect(w.origin_tags(), "origin's tags"):equals({})
    t:expect(trim(git(w.work, { "tag", "-l", "v1.0.1" })), "local tag"):equals("v1.0.1")
  end)

  prova.test("commit-changes off tags the checkout without a bump commit", {
    covers = { V .. "commit-changes-off", V .. "tag-marks-release" },
  }, function(t)
    local w = world(t, { props = "1.0.0" })
    local r = w.cut({ INPUT_COMMIT_CHANGES = "false" })
    expect_ok(t, r)
    t:expect(w.origin_tags()):equals({ "v1.0.1" })
    t:expect(#w.subjects(), "commits on main"):equals(1)
    t:expect(w.tag_commit("v1.0.1"), "the tag marks main"):equals(w.main())
  end)
end)

prova.describe("versions that are already tagged", function()
  prova.test("a props file behind the tags moves to the first free patch", { covers = V .. "never-reuse-a-tag" }, function(t)
    local w = world(t, { props = "1.0.0", tags = { "v1.0.1", "v1.0.2" } })
    local r = w.cut({})
    expect_ok(t, r)
    t:expect(r.out.tag):equals("v1.0.3")
    t:expect(w.origin_props()):contains("<VersionPrefix>1.0.3</VersionPrefix>")
  end)

  prova.test("an origin that can't be asked stops the run before any bump", { covers = V .. "unknown-is-not-free" }, function(t)
    local w = world(t, { props = "1.0.0" })
    git(w.work, { "remote", "set-url", "origin", w.root .. "/gone.git" })
    local r = w.cut({})
    t:expect(r.code, "exit code"):never():equals(0)
    t:expect(r.log):contains("git ls-remote failed")
    t:expect(trim(git(w.work, { "tag", "-l" })), "local tags"):equals("")
    t:expect(#lines(git(w.work, { "log", "--format=%s" })), "local commits"):equals(1)
  end)

  prova.test("50 taken versions in a row stop the run", { covers = V .. "skip-limit" }, function(t)
    local taken = {}
    for i = 1, 50 do taken[#taken + 1] = "v1.0." .. i end
    local w = world(t, { props = "1.0.0", tags = taken })
    local r = w.cut({})
    t:expect(r.code, "exit code"):never():equals(0)
    t:expect(r.log):contains("50 versions after 1.0.0 are already tagged")
    t:expect(#w.origin_tags(), "origin's tags"):equals(50)
    t:expect(#w.subjects(), "commits on main"):equals(1)
  end)
end)

prova.describe("rejected pushes", function()
  prova.test("another merge mid-run: the bump is redone on the branch tip", { covers = P .. "redo-from-tip" }, function(t)
    local w = world(t, { props = "1.0.0" })
    w.land_other(function(dir) fs.write(dir .. "/feature.txt", "other\n") end)
    local r = w.cut({})
    expect_ok(t, r)
    t:expect(r.out.tag):equals("v1.0.1")
    t:expect(w.subjects(), "main"):equals({ "Bump version to 1.0.1 [skip ci]", "other merge", "seed" })
    t:expect(w.tag_commit("v1.0.1"), "the tag marks main"):equals(w.main())
  end)

  prova.test("a concurrent release: the next version, one bump", {
    covers = { V .. "never-reuse-a-tag", P .. "redo-from-tip", P .. "one-bump-per-release" },
  }, function(t)
    local w = world(t, { props = "1.0.0" })
    local other = w.land_other(function(dir) fs.write(dir .. "/Directory.Build.props", props_xml("1.0.1")) end)
    git(other, { "tag", "-a", "v1.0.1", "-m", "v1.0.1" })
    git(other, { "push", "-q", "origin", "refs/tags/v1.0.1" })
    local r = w.cut({})
    expect_ok(t, r)
    t:expect(r.out.tag):equals("v1.0.2")
    t:expect(w.origin_tags()):equals({ "v1.0.1", "v1.0.2" })
    t:expect(count(w.subjects(), "Bump version to 1.0.2 [skip ci]"), "bump commits"):equals(1)
    t:expect(w.tag_commit("v1.0.2"), "the tag marks main"):equals(w.main())
  end)

  prova.test("a tag push rejected once is retried alone: no second bump", {
    covers = { P .. "tag-only-retry", P .. "one-bump-per-release" },
  }, function(t)
    local w = world(t, { props = "1.0.0" })
    w.reject("refs/tags/*", 1)
    local r = w.cut({})
    expect_ok(t, r)
    t:expect(r.out.tag):equals("v1.0.1")
    t:expect(w.origin_tags()):equals({ "v1.0.1" })
    t:expect(#w.subjects(), "commits on main"):equals(2)
    t:expect(w.tag_commit("v1.0.1"), "the tag marks main"):equals(w.main())
  end)

  prova.test("a branch push rejected once is redone from the tip", {
    covers = { P .. "redo-from-tip", P .. "one-bump-per-release" },
  }, function(t)
    local w = world(t, { props = "1.0.0" })
    w.reject("refs/heads/*", 1)
    local r = w.cut({})
    expect_ok(t, r)
    t:expect(r.out.tag):equals("v1.0.1")
    t:expect(w.origin_tags()):equals({ "v1.0.1" })
    t:expect(#w.subjects(), "commits on main"):equals(2)
  end)

  prova.test("a permanent rejection fails after 3 attempts and leaves no tag", { covers = P .. "bounded-attempts" }, function(t)
    local w = world(t, { props = "1.0.0" })
    w.reject("refs/tags/*", nil)
    local r = w.cut({})
    t:expect(r.code, "exit code"):never():equals(0)
    t:expect(r.log):contains("push failed after 3 attempts")
    t:expect(w.origin_tags(), "origin's tags"):equals({})
  end)

  -- Julian's review on #6: the props file was left bumped, so the retry bumped again.
  prova.test("commit-changes off: a rejected tag push still releases the next version", {
    covers = P .. "retry-from-unbumped-file",
  }, function(t)
    local w = world(t, { props = "1.0.0" })
    w.reject("refs/tags/*", 1)
    local r = w.cut({ INPUT_COMMIT_CHANGES = "false" })
    expect_ok(t, r)
    t:expect(r.out.tag, "tag output"):equals("v1.0.1")
    t:expect(w.origin_tags(), "origin's tags"):equals({ "v1.0.1" })
  end)
end)

prova.describe("a checkout that is not on a branch", function()
  local function detach(w)
    git(w.work, { "checkout", "-q", "--detach", "HEAD" })
  end

  prova.test("a push to a branch pushes the bump to that branch", { covers = P .. "branch-of-detached" }, function(t)
    local w = world(t, { props = "1.0.0" })
    detach(w)
    local r = w.cut({ GITHUB_REF = "refs/heads/main", GITHUB_REF_NAME = "main" })
    expect_ok(t, r)
    t:expect(w.origin_props()):contains("<VersionPrefix>1.0.1</VersionPrefix>")
    t:expect(w.tag_commit("v1.0.1"), "the tag marks main"):equals(w.main())
  end)

  for _, case in ipairs({
    { label = "a pull request", ref = "refs/pull/6/merge", name = "6/merge" },
    { label = "a tag", ref = "refs/tags/v9.9.9", name = "v9.9.9" },
    { label = "no ref", ref = "", name = "" },
  }) do
    prova.test("a run on " .. case.label .. " is refused: no branch is made, no tag is pushed", {
      covers = P .. "no-branch-refused",
    }, function(t)
      local w = world(t, { props = "1.0.0" })
      detach(w)
      local r = w.cut({ GITHUB_REF = case.ref, GITHUB_REF_NAME = case.name })
      t:expect(r.code, "exit code"):never():equals(0)
      t:expect(r.log):contains("not on a branch")
      t:expect(w.origin_branches(), "origin's branches"):equals({ "main" })
      t:expect(w.origin_tags(), "origin's tags"):equals({})
    end)
  end

  prova.test("skip-push needs no branch", { covers = P .. "skip-push-local" }, function(t)
    local w = world(t, { props = "1.0.0" })
    detach(w)
    expect_ok(t, w.cut({ INPUT_SKIP_PUSH = "true", GITHUB_REF = "refs/pull/6/merge" }))
  end)
end)
