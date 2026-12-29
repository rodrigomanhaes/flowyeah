#!/bin/bash
# Cross-reference consistency tests for flowyeah prose files.
# Run from anywhere: bash plugins/flowyeah/tests/test-consistency.sh

set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "$0")/.." && pwd)"

PASS=0
FAIL=0
TOTAL=0

# ── Key paths ────────────────────────────────────────────

README="$PLUGIN_DIR/../../README.md"
SCHEMA="$PLUGIN_DIR/config-schema.md"
SETUP="$PLUGIN_DIR/setup.md"
CHECK_SKILL="$PLUGIN_DIR/skills/check/SKILL.md"
BUILD_SKILL="$PLUGIN_DIR/skills/build/SKILL.md"
REVIEW_SKILL="$PLUGIN_DIR/skills/review/SKILL.md"
RESPOND_SKILL="$PLUGIN_DIR/skills/respond/SKILL.md"
STATUS_SKILL="$PLUGIN_DIR/skills/status/SKILL.md"

# ── Helpers ──────────────────────────────────────────────

assert_file_exists() {
    local label="$1" path="$2"
    TOTAL=$((TOTAL + 1))
    if [ -f "$path" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $label"
        echo "  expected file to exist: $path"
    fi
}

assert_contains() {
    local label="$1" pattern="$2" file="$3"
    TOTAL=$((TOTAL + 1))
    if grep -qF -- "$pattern" "$file"; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $label"
        echo "  expected to find: $pattern"
        echo "  in: $file"
    fi
}

assert_not_contains() {
    local label="$1" pattern="$2" file="$3"
    TOTAL=$((TOTAL + 1))
    if grep -qF -- "$pattern" "$file"; then
        FAIL=$((FAIL + 1))
        echo "FAIL: $label"
        echo "  expected NOT to find: $pattern"
        echo "  in: $file"
    else
        PASS=$((PASS + 1))
    fi
}

assert_count() {
    local label="$1" pattern="$2" file="$3" expected="$4"
    local got
    TOTAL=$((TOTAL + 1))
    got="$(grep -cF -- "$pattern" "$file" || true)"
    if [ "$got" -eq "$expected" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $label"
        echo "  expected $expected line(s) matching: $pattern"
        echo "  got $got in: $file"
    fi
}

# Print the dotted path of every key in the first ```yaml block after the
# line matching $2, derived from two-space indentation. A leaf name alone
# is ambiguous once two sections share it (commits.writer, pull_requests.writer).
yaml_key_paths() {
    local file="$1" heading="$2"
    awk -v heading="$heading" '
        $0 ~ heading { armed = 1 }
        armed && !inblock && /^```yaml/ { inblock = 1; next }
        inblock && /^```/ { exit }
        inblock && /^ *[a-z_]+:/ {
            level = (match($0, /[^ ]/) - 1) / 2
            name = $0; sub(/^ */, "", name); sub(/:.*/, "", name)
            path[level] = name
            out = path[0]
            for (i = 1; i <= level; i++) out = out "." path[i]
            print out
        }
    ' "$file"
}

assert_dir_in_list() {
    local label="$1" dirname="$2" list="$3"
    TOTAL=$((TOTAL + 1))
    if echo "$list" | grep -qxF "$dirname"; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $label"
        echo "  expected '$dirname' in list"
    fi
}

# ── Section: Critical files ──────────────────────────────

echo "=== Critical files ==="

assert_file_exists "config-schema.md exists" "$SCHEMA"
assert_file_exists "setup.md exists" "$SETUP"

for dir in "$PLUGIN_DIR"/adapters/*/; do
    name="$(basename "$dir")"
    # Directories starting with _ are shared docs, not platform adapters.
    case "$name" in _*) continue ;; esac
    assert_file_exists "adapter $name has connection.md" "$dir/connection.md"
done

for dir in "$PLUGIN_DIR"/skills/*/; do
    name="$(basename "$dir")"
    assert_file_exists "skill $name has SKILL.md" "$dir/SKILL.md"
done

# ── Section: Manifest version sync ───────────────────────
# The pre-commit hook bumps plugin.json and marketplace.json together, but
# git merges and --no-verify commits bypass it — drift must fail CI.

echo ""
echo "=== Manifest version sync ==="

PLUGIN_JSON="$PLUGIN_DIR/.claude-plugin/plugin.json"
MARKETPLACE_JSON="$PLUGIN_DIR/../../.claude-plugin/marketplace.json"

PLUGIN_VERSION=$(grep -o '"version": *"[^"]*"' "$PLUGIN_JSON" | sed 's/.*"\(.*\)"/\1/')

TOTAL=$((TOTAL + 1))
if [ -n "$PLUGIN_VERSION" ] && [ "$(printf '%s\n' "$PLUGIN_VERSION" | wc -l)" -eq 1 ]; then
    PASS=$((PASS + 1))
else
    FAIL=$((FAIL + 1))
    echo "FAIL: plugin.json declares exactly one version"
    echo "  got: $PLUGIN_VERSION"
fi

MARKETPLACE_VERSIONS=$(grep -o '"version": *"[^"]*"' "$MARKETPLACE_JSON" | sed 's/.*"\(.*\)"/\1/')

TOTAL=$((TOTAL + 1))
if [ "$(printf '%s\n' "$MARKETPLACE_VERSIONS" | wc -l)" -eq 2 ]; then
    PASS=$((PASS + 1))
else
    FAIL=$((FAIL + 1))
    echo "FAIL: marketplace.json declares exactly two version fields (metadata + plugin entry)"
    echo "  got: $MARKETPLACE_VERSIONS"
fi

for v in $MARKETPLACE_VERSIONS; do
    TOTAL=$((TOTAL + 1))
    if [ "$v" = "$PLUGIN_VERSION" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: marketplace.json version matches plugin.json"
        echo "  marketplace: $v, plugin: $PLUGIN_VERSION"
    fi
done

# ── Section: README cross-references ─────────────────────

echo ""
echo "=== README cross-references ==="

for dir in "$PLUGIN_DIR"/adapters/*/; do
    name="$(basename "$dir")"
    if [ -f "$dir/source.md" ]; then
        assert_contains "adapter $name listed in README Supported Sources" "$name:" "$README"
    fi
done

for dir in "$PLUGIN_DIR"/skills/*/; do
    name="$(basename "$dir")"
    assert_contains "skill $name listed in README Skills table" "flowyeah:$name" "$README"
done

# ── Section: Source adapter completeness ─────────────────

echo ""
echo "=== Source adapter completeness ==="

# Extract adapter names from README Supported Sources table rows.
# Lines contain patterns like gitlab:#, bugsink:, newrelic:, etc.
readme_adapters=""
while IFS= read -r line; do
    # Skip URL-style sources (https://...)
    echo "$line" | grep -q '://' && continue
    # Extract the lowercase prefix after "from " (e.g., gitlab from "from gitlab:#5588")
    prefix="$(echo "$line" | sed -n 's/.*from \([a-z]\{2,\}\):.*/\1/p')"
    if [ -n "$prefix" ]; then
        readme_adapters="$readme_adapters$prefix
"
    fi
done < <(sed -n '/^##* Supported Sources/,/^##/p' "$README" | grep '|.*:.*|')

readme_adapters="$(echo "$readme_adapters" | sed '/^$/d' | sort -u)"

while IFS= read -r adapter; do
    [ -z "$adapter" ] && continue
    assert_file_exists "README source $adapter has source.md" "$PLUGIN_DIR/adapters/$adapter/source.md"
done <<< "$readme_adapters"

# ── Section: Schema ↔ check skill annotated YAML ────────

echo ""
echo "=== Schema <-> check skill annotated YAML ==="

# Extract keys from config-schema.md Current Schema table.
# Lines like: | `key.subkey` | ... — extract text between backticks in first column.
schema_keys=""
while IFS= read -r line; do
    # Extract the key between backticks after the pipe
    key="$(echo "$line" | sed -n 's/^| `\([^`]*\)`.*/\1/p')"
    if [ -n "$key" ]; then
        schema_keys="$schema_keys$key
"
    fi
done < <(sed -n '/## Current Schema/,/^##/p' "$SCHEMA" | grep '^| `')

schema_keys="$(echo "$schema_keys" | sed '/^$/d')"
check_yaml_keys="$(yaml_key_paths "$CHECK_SKILL" '^### Example')"

while IFS= read -r key; do
    [ -z "$key" ] && continue
    # Skip adapter placeholder rows (contain '<')
    case "$key" in
        *\<*) continue ;;
    esac
    assert_dir_in_list "schema key '$key' in check SKILL.md annotated YAML" "$key" "$check_yaml_keys"
done <<< "$schema_keys"

# ── Section: pull_requests.writer ────────────────────────
# The PR/MR title and description get their own writer; with squash they are
# the only thing that survives the merge.

echo ""
echo "=== pull_requests.writer ==="

assert_dir_in_list "schema declares pull_requests.writer" "pull_requests.writer" "$schema_keys"
assert_dir_in_list "setup.md generates pull_requests.writer" "pull_requests.writer" "$(yaml_key_paths "$SETUP" '^## Generate')"
assert_dir_in_list "README example has pull_requests.writer" "pull_requests.writer" "$(yaml_key_paths "$README" '^## Project Configuration')"
assert_contains "setup.md asks for a PR/MR writer" "Use a PR/MR writer agent?" "$SETUP"
assert_contains "build delegates title and body to pull_requests.writer" "pull_requests.writer" "$BUILD_SKILL"
assert_contains "build rewrites title and body when the PR/MR already exists" "Update PR/MR" "$BUILD_SKILL"
# Whether to rewrite goes by the PR/MR author: the progress.md checkbox can
# lag behind a PR/MR an earlier session did open, and text someone else
# wrote is theirs. A PR/MR from an earlier run may carry hand-written text,
# so the new body is shown against the current one before it is applied.
assert_not_contains "build does not decide the rewrite by the progress checkbox" "this session created it" "$BUILD_SKILL"
assert_contains "build rewrites when the author is the current user" "author is the current user" "$BUILD_SKILL"
assert_contains "build keeps a PR/MR someone else opened" "opened by someone else keeps its title and body" "$BUILD_SKILL"
assert_contains "build confirms before rewriting a PR/MR from an earlier run" "diff -u" "$BUILD_SKILL"
assert_contains "build rewrites without asking on re-entry in the same run" "earlier in this run" "$BUILD_SKILL"
assert_contains "build skips the update when nothing changed" "identical to the current ones" "$BUILD_SKILL"
assert_contains "build keeps title and body when the author cannot be read" "cannot be read" "$BUILD_SKILL"
# The confirmation stops a pipeline that otherwise runs 7a-7c without
# stopping, so it must end the turn; asked again on every 7b fix iteration,
# a refusal would turn into a nag.
assert_contains "build asks the rewrite as a Two-Turn Stop" "Two-Turn Stop for the title and body" "$BUILD_SKILL"
assert_contains "build keeps a refusal for the rest of the run" "A refusal holds for the rest of this run" "$BUILD_SKILL"
assert_contains "build existing-PR check reads the current title" "number,url,title,state,author,body" "$BUILD_SKILL"

# ── Section: hooks.pr.before_merge ───────────────────────
# The one project hook that runs before an irreversible act, so the only one
# that may stop the pipeline instead of being best-effort.

echo ""
echo "=== hooks.pr.before_merge ==="

assert_dir_in_list "setup.md generates hooks.pr.before_merge" "hooks.pr.before_merge" "$(yaml_key_paths "$SETUP" '^## Generate')"
assert_dir_in_list "README example has hooks.pr.before_merge" "hooks.pr.before_merge" "$(yaml_key_paths "$README" '^## Project Configuration')"
assert_contains "setup.md questions mention before_merge hook" "\`before_merge\` —" "$SETUP"
assert_contains "schema validates before_merge path" "hooks.pr.before_merge must be a relative path" "$SCHEMA"
assert_contains "schema validates before_merge file" "hooks.pr.before_merge file not found" "$SCHEMA"
assert_contains "build has the before-merge step" "### 7b2. Before-Merge Hook" "$BUILD_SKILL"
assert_contains "build 7b routes to 7b2" "**CI passes AND review clean** → proceed to step 7b2" "$BUILD_SKILL"
assert_contains "build 7c gates on 7b2" "**GATE — verify Step 7b2 before proceeding.**" "$BUILD_SKILL"
assert_contains "build progress template has 7b2" "- [ ] Before-merge hook (7b2)" "$BUILD_SKILL"
assert_contains "build marks 7b2 N/A without a hook" "N/A — no before_merge hook" "$BUILD_SKILL"
assert_contains "build re-runs 7b2 after a HEAD change" "7b2 runs again" "$BUILD_SKILL"
assert_contains "build caps hook-driven restarts" "changed \`HEAD\` three times" "$BUILD_SKILL"
assert_contains "build defaults a missing restart counter" "absent counts as 0" "$BUILD_SKILL"
assert_contains "build resets the restart counter when the user continues" "reset \`Before-merge restarts\` to 0" "$BUILD_SKILL"
assert_contains "build step 7 lists 7b2 in the delivery chain" "7a → 7b → 7b2 → 7c" "$BUILD_SKILL"
assert_contains "build verification gate runs on 7b2 restarts" "when step 7b or 7b2 restarts from step 5" "$BUILD_SKILL"
assert_contains "build step 7 is re-entered by 7b2 restarts" "restarts from 7b2 re-enter this step" "$BUILD_SKILL"
assert_contains "build stop table lists a stopped before-merge hook" "| Before-merge hook stops |" "$BUILD_SKILL"
assert_contains "build stop table lists the before-merge restart cap" "| Before-merge hook changes \`HEAD\` 3x |" "$BUILD_SKILL"
assert_contains "build re-runs 7b2 after a merge-failure rebase" "run step 7b2 again before retrying the merge" "$BUILD_SKILL"
assert_contains "build 7c gate handles a progress file without the 7b2 line" "has no \`Before-merge hook (7b2)\` line" "$BUILD_SKILL"
assert_contains "build hooks table lists before_merge" "| \`hooks.pr.before_merge\` |" "$BUILD_SKILL"
# A pre-hook SHA snapshot is overwritten when an interrupted 7b2 re-runs;
# the pushed head 7b's CI ran on survives a crash or compaction.
assert_contains "build compares HEAD with the pushed head" "git rev-parse @{upstream}" "$BUILD_SKILL"
assert_contains "build lets the user override a stopped hook past the 7c gate" "overridden by user" "$BUILD_SKILL"
assert_contains "build reopens 7b when the hook moves HEAD" "uncheck \`CI + code review (7b)\`" "$BUILD_SKILL"
assert_contains "build runs a hook file not yet on the default branch" "not on the default branch yet" "$BUILD_SKILL"
assert_contains "build stops on a hook that leaves the tree dirty" "left uncommitted changes" "$BUILD_SKILL"

# ── Section: Validation rules integrity ──────────────────

echo ""
echo "=== Validation rules integrity ==="

# Check that every validation rule has a non-empty error message (3rd pipe-delimited column).
while IFS= read -r line; do
    # Skip header and separator rows
    case "$line" in
        *"| Rule"*) continue ;;
        *"|---"*) continue ;;
    esac
    # Extract the message (4th field = 3rd pipe-delimited column after Rule, Severity)
    message="$(echo "$line" | awk -F'|' '{print $4}' | sed 's/^ *//;s/ *$//')"
    rule="$(echo "$line" | awk -F'|' '{print $2}' | sed 's/^ *//;s/ *$//')"
    TOTAL=$((TOTAL + 1))
    if [ -n "$message" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: validation rule has empty message"
        echo "  rule: $rule"
    fi
done < <(sed -n '/## Validation Rules/,/^## /p' "$SCHEMA" | grep '^|' | grep -v '^| Rule' | grep -v '^|---')

# Check that every deprecated key has migration instructions (3rd pipe-delimited column).
while IFS= read -r line; do
    case "$line" in
        *"| Key"*) continue ;;
        *"|---"*) continue ;;
    esac
    migration="$(echo "$line" | awk -F'|' '{print $4}' | sed 's/^ *//;s/ *$//')"
    key="$(echo "$line" | awk -F'|' '{print $2}' | sed 's/^ *//;s/ *$//')"
    TOTAL=$((TOTAL + 1))
    if [ -n "$migration" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: deprecated key has no migration instructions"
        echo "  key: $key"
    fi
done < <(sed -n '/## Deprecated Keys/,/^## /p' "$SCHEMA" | grep '^|' | grep -v '^| Key' | grep -v '^|---')

# ── Section: Adapter tree in build SKILL.md ──────────────

echo ""
echo "=== Adapter tree in adapters/README.md ==="

# Extract adapter names from the ASCII tree in build SKILL.md.
# Lines like: ├── gitlab/  or └── newrelic/  or └── _shared/
# Use sed to extract the adapter directory name.
tree_adapters="$(grep -E "(├── |└── )[a-z_]+/" "$PLUGIN_DIR/adapters/README.md" | sed "s/.*[├└]── //; s/\/.*//" | sort -u)"

# Actual adapter directories
real_adapters="$(ls -d "$PLUGIN_DIR"/adapters/*/ 2>/dev/null | xargs -n1 basename | sort -u)"

# Every real adapter directory is in the tree
while IFS= read -r adapter; do
    [ -z "$adapter" ] && continue
    assert_dir_in_list "real adapter $adapter in adapters/README.md tree" "$adapter" "$tree_adapters"
done <<< "$real_adapters"

# Every tree entry has an actual directory
while IFS= read -r adapter; do
    [ -z "$adapter" ] && continue
    TOTAL=$((TOTAL + 1))
    if [ -d "$PLUGIN_DIR/adapters/$adapter" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: tree entry '$adapter' has no adapter directory"
    fi
done <<< "$tree_adapters"

# ── Section: Setup template ↔ schema ───────────────────

echo ""
echo "=== Setup template <-> schema ==="

# Extract the YAML template block from setup.md (between "```yaml" and "```" in the ## Generate section)
SETUP_TEMPLATE=$(sed -n '/^## Generate/,/^## /p' "$SETUP" | sed -n '/^```yaml/,/^```/p')

# Every non-adapter, non-wildcard schema key's leaf should appear in the template
while IFS= read -r key; do
    [ -z "$key" ] && continue
    # Skip adapter placeholder rows (contain '<')
    case "$key" in
        *\<*) continue ;;
    esac
    leaf="$(echo "$key" | sed 's/.*\.//')"
    assert_contains "schema key '$key' (leaf: $leaf) in setup.md YAML template" "$leaf:" "$SETUP"
done <<< "$schema_keys"

# Hooks must use nested structure (hooks.pr.*), not flat (hooks.after_merge)
# The YAML template should contain "  pr:" under hooks, and "    after_create:" / "    after_merge:" under pr
assert_contains "setup.md template has nested hooks.pr structure" "  pr:" "$SETUP"
assert_contains "setup.md template has hooks.pr.after_create" "after_create:" "$SETUP"
assert_contains "setup.md template has hooks.pr.after_merge" "after_merge:" "$SETUP"

# The YAML template must NOT contain the deprecated flat hooks.after_merge pattern
# (i.e., "after_merge:" should only appear under "pr:", not directly under "hooks:")
TOTAL=$((TOTAL + 1))
FLAT_HOOKS=$(echo "$SETUP_TEMPLATE" | grep -E '^  after_merge:' || true)
if [ -z "$FLAT_HOOKS" ]; then
    PASS=$((PASS + 1))
else
    FAIL=$((FAIL + 1))
    echo "FAIL: setup.md template has deprecated flat hooks.after_merge"
    echo "  expected: hooks.pr.after_merge (nested)"
    echo "  found: hooks.after_merge (flat)"
fi

# Setup questions should mention after_create hook point
assert_contains "setup.md questions mention after_create hook" "after_create" "$SETUP"

# ── Section: Build invariant integrity ───────────────────
# Build must never checkout/pull in the primary checkout; worktrees are
# based on origin/$DEFAULT_BRANCH after a refs-only fetch, and artifact
# ignoring goes through info/exclude instead of the primary's .gitignore.

echo ""
echo "=== Build invariant integrity ==="

# The invariant is shared by build, review and respond. Each used to enumerate
# the same ~19 forbidden git commands inline — three copies of a list whose
# only executable form is tree-guard.sh. The enumeration now lives in
# primary-checkout.md; the skills state the positive rule and point at it.

PRIMARY_CHECKOUT="$PLUGIN_DIR/primary-checkout.md"

assert_file_exists "primary-checkout.md exists" "$PRIMARY_CHECKOUT"
assert_contains "primary-checkout.md enumerates the forbidden commands" "git cherry-pick" "$PRIMARY_CHECKOUT"
assert_contains "primary-checkout.md carries the read-only command table" 'git show <sha>:<file>' "$PRIMARY_CHECKOUT"

for skill in build review respond; do
    assert_contains "$skill points at primary-checkout.md" "primary-checkout.md" "$PLUGIN_DIR/skills/$skill/SKILL.md"
    assert_not_contains "$skill does not re-enumerate the forbidden commands" "git cherry-pick" "$PLUGIN_DIR/skills/$skill/SKILL.md"
done

assert_not_contains "build never checkouts/pulls the primary" 'git checkout $DEFAULT_BRANCH && git pull' "$BUILD_SKILL"
assert_contains "build ignores artifacts via info/exclude" "info/exclude" "$BUILD_SKILL"
assert_contains "build ignores the primary's first-run flowyeah.yml so merging the branch can overwrite it" 'echo "/flowyeah.yml" >> "$EXCLUDE"' "$BUILD_SKILL"
assert_contains "build force-adds the copied flowyeah.yml past that exclude rule" "git add -f flowyeah.yml" "$BUILD_SKILL"
assert_contains "README lists pr-review-toolkit as a prerequisite" "/plugin install pr-review-toolkit@claude-plugins-official" "$README"
assert_contains "setup offers to install missing default review agents" "/plugin install pr-review-toolkit@claude-plugins-official" "$SETUP"
assert_contains "setup offers general-purpose when default review agents are missing" "fall back to \`general-purpose\`" "$SETUP"
assert_not_contains "build --on-branch avoids broken porcelain grep" 'grep -B1 "branch refs/heads' "$BUILD_SKILL"

# The schema declares hooks.after_merge (flat) removed — build must not
# keep honoring it as a working fallback.
assert_not_contains "build does not honor the removed flat hooks.after_merge" "Backward compatibility" "$BUILD_SKILL"

# Rollback must delete the local branch too, or the claim rule permanently
# skips the retried task; bare invocations must resume active sessions
# before falling back to plan resume.
assert_contains "rollback deletes the local branch" "git branch -D" "$BUILD_SKILL"
assert_contains "bare invocation resumes active sessions before plans" "Active sessions take precedence" "$BUILD_SKILL"

# On merge: manual / ask-no the session pauses (Awaiting Merge) — the task is
# never marked done and the worktree never destroyed while the PR is open.
assert_contains "build pauses unmerged sessions as Awaiting Merge" "Awaiting Merge" "$BUILD_SKILL"
assert_not_contains "manual merge path does not route to mark-done" "Skip directly to step 9" "$BUILD_SKILL"
assert_not_contains "ask-no path does not route to mark-done" "skip to step 9 and 10" "$BUILD_SKILL"

# ── Section: Two-Turn Stop ───────────────────────────────
# Every `ask`-mode setting splits the question and the action across two
# response turns. The protocol was spelled out in full at both call sites
# (issue creation, merge decision) plus a red-flag table plus Never bullets.
# One named section owns it now; the call sites name it and move on.

echo ""
echo "=== Two-Turn Stop ==="

assert_contains "build declares the Two-Turn Stop" "## Two-Turn Stop" "$BUILD_SKILL"
assert_count "build spells the protocol exactly once" "Turn 1 —" "$BUILD_SKILL" 1
assert_contains "status reuses build's Two-Turn Stop by name" "Two-Turn Stop" "$PLUGIN_DIR/skills/status/SKILL.md"

# ── Section: build's disclosed reference ─────────────────
# build carried its two flag branches, its session-file schemas and a copy of
# the adapter tree inline — material most runs never reach, in the longest
# SKILL.md of the five. Each moved behind a pointer from the step that needs
# it. The pointers are what make the material reachable, so they are asserted.

echo ""
echo "=== build's disclosed reference ==="

assert_file_exists "on-branch reference exists" "$PLUGIN_DIR/skills/build/on-branch.md"
assert_file_exists "intermittent reference exists" "$PLUGIN_DIR/skills/build/intermittent.md"
assert_file_exists "session-files reference exists" "$PLUGIN_DIR/skills/build/session-files.md"
assert_file_exists "adapters README exists" "$PLUGIN_DIR/adapters/README.md"

assert_contains "build step 3 points at the on-branch flow" "on-branch.md" "$BUILD_SKILL"
assert_contains "build step 4 points at the intermittent escalation" "intermittent.md" "$BUILD_SKILL"
assert_contains "build points at the session-file schemas" "session-files.md" "$BUILD_SKILL"
assert_contains "build points at the adapter reference" "adapters/README.md" "$BUILD_SKILL"

# The escalation levels and the attach flow must not survive in both places.
assert_not_contains "build does not inline the on-branch attach script" "Diverged local branch" "$BUILD_SKILL"
assert_not_contains "build does not inline the escalation levels" "Framework-specific bisect" "$BUILD_SKILL"
assert_contains "on-branch.md carries the attach flow" "Diverged local branch" "$PLUGIN_DIR/skills/build/on-branch.md"
assert_contains "intermittent.md carries the escalation levels" "Framework-specific bisect" "$PLUGIN_DIR/skills/build/intermittent.md"

# progress.md's Pipeline checklist stays inline: every GATE names its items.
assert_contains "build keeps the pipeline checklist inline" "After-merge hooks (8)" "$BUILD_SKILL"

# ── Section: Descriptions carry triggers, not identity ───
# Every skill's `description:` sits in the context window on every turn. It
# earns that place by listing what should invoke the skill — not by restating
# the pipeline the body already documents. Flags that route a run down a
# different path (--own, finalize) are triggers and must appear.

echo ""
echo "=== Descriptions carry triggers, not identity ==="

for skill in build check respond review status; do
    f="$PLUGIN_DIR/skills/$skill/SKILL.md"
    desc="$(grep -m1 '^description:' "$f")"
    TOTAL=$((TOTAL + 1))
    if [ "${#desc}" -le 200 ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $skill description stays under 200 chars"
        echo "  got ${#desc}: $desc"
    fi
done

assert_contains "review description names --own" "--own" "$REVIEW_SKILL"
assert_contains "review description names finalize" "finalize" "$REVIEW_SKILL"

TOTAL=$((TOTAL + 1))
if grep -m1 '^description:' "$RESPOND_SKILL" | grep -qF -- "--own"; then
    PASS=$((PASS + 1))
else
    FAIL=$((FAIL + 1))
    echo "FAIL: respond description names its --own branch"
fi

# ── Section: Rules live with the step they govern ────────
# Each skill ended with a `## Never` list that restated rules already stated
# in the steps that enforce them — or that the user's own CLAUDE.md already
# forbids. The few bullets carrying something unique moved into their step.

echo ""
echo "=== Rules live with the step they govern ==="

for skill in build review respond; do
    assert_not_contains "$skill has no trailing Never list" "## Never" "$PLUGIN_DIR/skills/$skill/SKILL.md"
done

assert_contains "build's cleanup gate explains the injection hook" "repeats unchecked" "$BUILD_SKILL"
assert_contains "review step 6 forbids skipping the review type question" "Skipping this question" "$REVIEW_SKILL"
assert_contains "review step 7 names the wrong gh invocation" "gh pr review --comment --body" "$REVIEW_SKILL"
assert_contains "review step 7 keeps the open-thread rationale" "stop-point" "$REVIEW_SKILL"

# ── Section: Worktree naming contract ────────────────────
# Worktree dirs are the branch name with '/' flattened to '-' (declared in
# worktree-lifecycle.md). Raw branch names nest directories and break every
# single-level glob (status scans, crash recovery, tree-guard guidance).

echo ""
echo "=== Worktree naming contract ==="

LIFECYCLE="$PLUGIN_DIR/worktree-lifecycle.md"

assert_contains "worktree-lifecycle declares the slug rule" "tr '/' '-'" "$LIFECYCLE"
assert_not_contains "respond does not address worktree dirs by raw branch name" "worktrees/<branch>" "$RESPOND_SKILL"
assert_not_contains "tree-guard does not point at raw-branch worktree path" 'worktrees/${CURRENT_BRANCH}' "$PLUGIN_DIR/hooks/tree-guard.sh"
assert_not_contains "worktree-lifecycle uses numbered respond state filename" "respond-state.md" "$LIFECYCLE"
# A branch's worktree may live outside .flowyeah/ (created by hand or by another tool);
# git refuses a second worktree for the same branch, so respond must ask git where it is.
assert_contains "respond locates the branch worktree through git" "git worktree list --porcelain" "$RESPOND_SKILL"
assert_not_contains "respond preflight does not require the worktree under .flowyeah/" "Verify a directory exists at" "$RESPOND_SKILL"

# The skill loader replaces $0, $1... in a SKILL.md with the arguments the
# skill was called with, so an awk field written that way reaches the agent
# broken. $(0) is the same field to awk and is left alone.
for skill in "$PLUGIN_DIR"/skills/*/SKILL.md; do
    TOTAL=$((TOTAL + 1))
    if positional=$(grep -nE '\$[0-9]' "$skill"); then
        FAIL=$((FAIL + 1))
        echo "FAIL: ${skill#"$PLUGIN_DIR"/} has no \$<digit>"
        echo "$positional"
    else
        PASS=$((PASS + 1))
    fi
done

# ── Section: Build reviewer checkouts ────────────────────
# Review agents can write, and have edited production files to test a
# hypothesis. Step 7b gives each one its own detached checkout inside the
# build worktree, so the build owns it by containment: status never sees it
# as an orphan, and its name cannot collide with a review's PR-numbered
# checkout under .flowyeah/review-worktrees/.

echo ""
echo "=== Build reviewer checkouts ==="

section_of() {
    awk -v h="$1" '$0 == h {f=1; next} f && /^#{2,3} / {exit} f' "$2"
}
CI_LOOP="$(mktemp)"
CRASH_RECOVERY="$(mktemp)"
section_of "### 7b. CI + Code Review Loop" "$BUILD_SKILL" > "$CI_LOOP"
section_of "### Crash Recovery" "$BUILD_SKILL" > "$CRASH_RECOVERY"

assert_contains "7b gives each agent a checkout inside the build worktree" ".flowyeah/review-checkouts/<agent>/" "$CI_LOOP"
assert_contains "7b pins the checkouts to the pushed head" "git rev-parse @{upstream}" "$CI_LOOP"
assert_contains "7b creates detached checkouts" "git worktree add -q --detach" "$CI_LOOP"
assert_contains "7b tells agents not to run tests in the checkout" "Do not run tests" "$CI_LOOP"
assert_contains "7b checks each checkout for mutations" 'git -C "$CHECKOUT" status --porcelain' "$CI_LOOP"
assert_contains "crash recovery removes reviewer checkouts left by a dead round" "review-checkouts" "$CRASH_RECOVERY"
# Removing the build worktree deletes the nested checkouts without a word and
# leaves their registrations behind as prunable.
assert_contains "teardown removes reviewer checkouts before the build worktree" "review-checkouts" "$LIFECYCLE"
assert_contains "teardown prunes registrations whose directory is gone" "git worktree prune" "$LIFECYCLE"
rm -f "$CI_LOOP" "$CRASH_RECOVERY"

# ── Section: State-file lifecycle ────────────────────────
# Every state file must have an owner that removes it — leftovers keep
# tree-guard armed against the branch indefinitely.

echo ""
echo "=== State-file lifecycle ==="

assert_contains "review finalize cleans up leftover respond state" "respond-state-{N}.md" "$PLUGIN_DIR/skills/review/SKILL.md"


# status must know every artifact class the pipelines create.
assert_contains "status scans review worktrees" "review-worktrees" "$STATUS_SKILL"
assert_contains "status checks Worktree: references before calling a worktree orphaned" "Worktree:" "$STATUS_SKILL"
assert_contains "status clean handles respond-decisions files" "respond-decisions" "$STATUS_SKILL"
# review finalize deletes review-target-{N}.diff; status clean claims the same set.
assert_contains "status clean removes the review target diff" "review-target-{N}.diff" "$STATUS_SKILL"
assert_contains "status orphan sweep covers review target diffs" ".flowyeah/review-target-*.diff" "$STATUS_SKILL"
assert_not_contains "status counts nested subtasks in plans" "grep -c '^\- \[" "$STATUS_SKILL"

# ── Section: Merged-session cleanup ──────────────────────
# Branch existence is not merge status: a merged branch that still exists
# locally keeps its worktree and state files alive forever. clean resolves
# merge state through the git host, and degrades loudly when it cannot.

echo ""
echo "=== Merged-session cleanup ==="

assert_contains "status clean has a merged-session category" "Merged sessions" "$STATUS_SKILL"
assert_contains "status clean resolves merge state via the git host" "git_host" "$STATUS_SKILL"
assert_contains "status clean skips the category when the host is unreachable" "Skip the category" "$STATUS_SKILL"
assert_contains "status clean treats a failed query as unknown, not unmerged" "Unknown is not unmerged" "$STATUS_SKILL"
assert_contains "status clean reports branches it could not resolve" "Unresolved" "$STATUS_SKILL"

# A merged build session still owes steps 8-10 (after-merge hooks, mark task
# done). clean completes them itself, but only behind a confirmation that
# names them — step 8 runs user-authored hook instructions that write to
# external systems, so a generic "remove this?" would understate the action.
assert_contains "status clean completes deferred build steps itself" "Complete and remove" "$STATUS_SKILL"
assert_contains "status clean delegates the deferred steps to build's procedure" "flowyeah:build" "$STATUS_SKILL"
assert_contains "status clean names the after-merge hook in the confirmation" "hooks.pr.after_merge" "$STATUS_SKILL"
assert_contains "status clean honors build's step gates" "progress.md" "$STATUS_SKILL"

# Closed-without-merging is a rework-or-discard judgment (build's rollback
# writes a post-mortem), not cleanup. clean reports it and stops.
assert_contains "status clean does not auto-roll-back closed sessions" "Pipeline Rollback" "$STATUS_SKILL"

# Both hosting adapters must document the state query clean (and build's
# Awaiting Merge resume) depends on.
assert_contains "github hosting documents a PR state query" "Query PR State" "$PLUGIN_DIR/adapters/github/hosting.md"
assert_contains "gitlab hosting documents an MR state query" "Query MR State" "$PLUGIN_DIR/adapters/gitlab/hosting.md"

# The blanket "never force-remove" rule contradicted category 6, which forces
# removal of review worktrees via review finalize. The ban is about worktrees
# that can hold work.
assert_contains "force-removal ban is scoped to worktrees holding work" "build and respond worktrees" "$STATUS_SKILL"

# ── Section: Finding presentation contract ───────────────
# Both skills render Finding Cards before asking for a decision. A decision
# prompt issued without the cards on screen asks the user to judge findings
# they cannot see (observed: review step 5 jumped from consolidation straight
# to the batch-decision question).
#
# The card template itself lives in finding-card.md. Both skills pointed at
# their own copy before, prefixed with "keep the two in sync" — and the copies
# had already drifted. Re-declaring the template in a skill fails here.

echo ""
echo "=== Finding presentation contract ==="


FINDING_CARD="$PLUGIN_DIR/finding-card.md"

assert_contains "review step 5 renders cards before asking" "Render before you ask" "$REVIEW_SKILL"
assert_contains "respond step 4 renders cards before asking" "Render before you ask" "$RESPOND_SKILL"
assert_contains "respond step 4 acknowledges remarks that ask for nothing in one prompt" "[a] acknowledge all  [t] triage one by one" "$RESPOND_SKILL"
assert_contains "review step 5 links the PR/MR above the cards" "Link before the cards" "$REVIEW_SKILL"
assert_contains "review state file keeps the PR/MR URL for recovery" "URL: <web URL" "$REVIEW_SKILL"
assert_contains "respond step 4 links the PR/MR above each card" "Link above each card" "$RESPOND_SKILL"
assert_contains "respond state file keeps the PR/MR URL for recovery" "URL: <web URL" "$RESPOND_SKILL"
# Respond takes the URL from the review adapter's Identify section.
assert_contains "respond identifies the PR/MR through the review adapter" 'the "Identify the PR" section of `adapters/<git_host>/review.md`' "$RESPOND_SKILL"
assert_contains "github review adapter returns the PR url" "headRefName,baseRefName,url," "$PLUGIN_DIR/adapters/github/review.md"
assert_contains "gitlab review adapter returns the MR web_url" "target_branch, web_url," "$PLUGIN_DIR/adapters/gitlab/review.md"
# Each thread comment carries its own link, shown above its card.
assert_contains "github respond adapter returns each thread comment url" "url: .comments.nodes[0].url" "$PLUGIN_DIR/adapters/github/respond.md"
assert_contains "gitlab respond adapter builds each discussion note url" '($mr_url + "#note_" + (.notes[0].id | tostring))' "$PLUGIN_DIR/adapters/gitlab/respond.md"
assert_contains "respond step 4 links the comment above its card" "Comment: <url>" "$RESPOND_SKILL"
# A bot's remark that repeats its own thread has no card: the thread's decision
# covers it, so each step that handles the thread has to carry the remark along.
assert_contains "respond step 2 attaches a bot's repeated remark to its thread" "attach it to that thread's entry as \`Also: <url>\`" "$RESPOND_SKILL"
assert_contains "respond decisions keep the attached remark's id for the reaction" "- Also: <subject_id> <url>" "$RESPOND_SKILL"
assert_contains "respond step 8 reacts to an attached remark" "**Attached to a thread:**" "$RESPOND_SKILL"
assert_contains "review state file records the round number" "Round: <n>" "$REVIEW_SKILL"
assert_contains "review counts rounds from own discussion timestamps" "more than 30 minutes" "$REVIEW_SKILL"
assert_contains "review --own carries the round across overwrites" "previous file's \`Round:\` plus 1" "$REVIEW_SKILL"
assert_contains "review step 5 shows the round above the cards" "PR #{N} · round {n}: {title}" "$REVIEW_SKILL"

assert_file_exists "finding-card.md exists" "$FINDING_CARD"
assert_contains "finding-card.md carries the card template" "Label:      " "$FINDING_CARD"
assert_contains "finding-card.md documents the previously-raised variant" "PREVIOUSLY RAISED" "$FINDING_CARD"
assert_contains "finding-card.md documents the praise variant" "Confidence: —" "$FINDING_CARD"
assert_contains "review gates praise on code_review.praise" "code_review.praise" "$REVIEW_SKILL"
assert_not_contains "review does not demand praise unconditionally" "**Include at least one \`praise\`:**" "$REVIEW_SKILL"

assert_contains "review points at the shared card spec" "finding-card.md" "$REVIEW_SKILL"
assert_contains "respond points at the shared card spec" "finding-card.md" "$RESPOND_SKILL"

assert_not_contains "review does not re-declare the card template" "Label:      " "$REVIEW_SKILL"
assert_not_contains "respond does not re-declare the card template" "Label:      " "$RESPOND_SKILL"

# ── Section: Requirements contract ──
# Criteria travel from the source to the merge: mission.md keeps the source's
# wording apart from what the session added, build checks the diff against them
# before pushing, and a PR with no source issue carries them for review. The
# three dimensions live in requirements-check.md, shared by build and review.

echo ""
echo "=== Requirements contract ==="

REQUIREMENTS_CHECK="$PLUGIN_DIR/requirements-check.md"
SESSION_FILES="$PLUGIN_DIR/skills/build/session-files.md"

assert_file_exists "requirements-check.md exists" "$REQUIREMENTS_CHECK"
assert_contains "requirements-check.md defines completeness" "**Completeness:**" "$REQUIREMENTS_CHECK"
assert_contains "requirements-check.md defines scope" "**Scope:**" "$REQUIREMENTS_CHECK"
assert_contains "requirements-check.md defines coherence" "**Coherence:**" "$REQUIREMENTS_CHECK"
assert_contains "build points at the shared check" "requirements-check.md" "$BUILD_SKILL"
assert_contains "review points at the shared check" "requirements-check.md" "$REVIEW_SKILL"
assert_not_contains "review does not re-declare the dimensions" "**Completeness:**" "$REVIEW_SKILL"

assert_contains "mission.md separates criteria copied from the source" "### From source" "$SESSION_FILES"
assert_contains "mission.md separates criteria the session added" "### Added" "$SESSION_FILES"
assert_contains "mission.md records departures from the source" "## Changes from source" "$SESSION_FILES"

assert_contains "build checks criteria before pushing" "### 6a. Criteria Check" "$BUILD_SKILL"
assert_contains "build lists the criteria check in the pipeline checklist" "- [ ] Criteria check (6a)" "$BUILD_SKILL"
assert_contains "build asks approval of criteria the session wrote" "Awaiting criteria approval" "$BUILD_SKILL"
assert_contains "build carries criteria into a PR with no source issue" "## Criteria" "$BUILD_SKILL"
assert_contains "review reads criteria from the PR description" "## Criteria" "$REVIEW_SKILL"

# ── Section: No personalization in distributed instructions ──
# The plugin ships to arbitrary users — skill/adapter prose must not
# hardcode a person's name (LICENSE and manifest author are fine).

echo ""
echo "=== No personalization in distributed instructions ==="

for f in "$PLUGIN_DIR"/skills/*/SKILL.md "$PLUGIN_DIR"/adapters/*/*.md "$PLUGIN_DIR"/adapters/_shared/*.md; do
    assert_not_contains "$(basename "$(dirname "$f")")/$(basename "$f") has no hardcoded user name" "Rodrigo" "$f"
done

assert_contains "plugin manifest points at the GitHub repo" "github.com" "$PLUGIN_DIR/.claude-plugin/plugin.json"

# ── Section: GitHub adapter template validity ────────────
# Known-bad command patterns that fail at runtime against real gh/jq.

echo ""
echo "=== GitHub adapter template validity ==="

GH_ADAPTER="$PLUGIN_DIR/adapters/github"

# jq string interpolation is \(...) — a double backslash reaches jq as a
# literal backslash and the expression outputs itself instead of the value.
for f in "$GH_ADAPTER"/*.md; do
    assert_not_contains "$(basename "$f") has no double-backslash jq interpolation" '\\(' "$f"
done

# gh api --field never parses JSON literals — arrays arrive as strings and
# the reviews endpoint rejects them with 422. Arrays must go via --input.
assert_not_contains "review.md does not pass comments array via --field" "--field 'comments=" "$GH_ADAPTER/review.md"

# gh pr checks --json has no conclusion/detailsUrl fields (bucket/link exist).
assert_not_contains "hosting.md does not use invalid gh pr checks field conclusion" "conclusion" "$GH_ADAPTER/hosting.md"
assert_not_contains "hosting.md does not use invalid gh pr checks field detailsUrl" "detailsUrl" "$GH_ADAPTER/hosting.md"

# gh's --jq flag takes a single expression string; it has no --arg option.
assert_not_contains "connection.md does not pass --arg to gh --jq" "--jq --arg" "$GH_ADAPTER/connection.md"

# Multi-line bodies go via --body-file (connection.md contract); gh pr view
# for a branch returns non-open PRs, so reuse must check state.
assert_not_contains "hosting.md does not pass bodies inline" '--body "' "$GH_ADAPTER/hosting.md"
assert_not_contains "source.md does not pass bodies inline" '--body "' "$GH_ADAPTER/source.md"
assert_contains "hosting.md existing-PR check reads state" "number,url,title,state" "$GH_ADAPTER/hosting.md"
# Build step 7 rewrites an open PR's title and body only when its author is
# the current user, and shows the current body against the new one first.
assert_contains "hosting.md documents the current user" "## Get Current User" "$GH_ADAPTER/hosting.md"
assert_contains "hosting.md current user reads the login" "gh api user --jq .login" "$GH_ADAPTER/hosting.md"
assert_contains "hosting.md existing-PR check reads author and body" "number,url,title,state,author,body" "$GH_ADAPTER/hosting.md"
assert_contains "respond.md paginates the reviews endpoint" "--paginate" "$GH_ADAPTER/respond.md"

# ResolveReviewThreadPayload exposes `thread`, not `reviewThread`; GraphQL
# validates the whole document first, so the bad field means no thread is resolved.
assert_not_contains "respond.md resolve mutation does not select reviewThread" "reviewThread {" "$GH_ADAPTER/respond.md"
assert_contains "respond.md resolve mutation selects thread" "thread { isResolved }" "$GH_ADAPTER/respond.md"

# ── Section: GitLab adapter template validity ────────────
# Free-text values must use --form-string (curl --form interprets leading
# @/< as file references); re-request must remove-then-re-add reviewers.

echo ""
echo "=== GitLab adapter template validity ==="

GL_ADAPTER="$PLUGIN_DIR/adapters/gitlab"

assert_not_contains "hosting.md description uses form-string" '--form "description=' "$GL_ADAPTER/hosting.md"
assert_not_contains "hosting.md title uses form-string" '--form "title=' "$GL_ADAPTER/hosting.md"
assert_not_contains "hosting.md squash message uses form-string" '--form "squash_commit_message=' "$GL_ADAPTER/hosting.md"
assert_not_contains "review.md note body uses form-string" '--form "body=' "$GL_ADAPTER/review.md"
assert_not_contains "respond.md reply body uses form-string" '--form "body=' "$GL_ADAPTER/respond.md"
assert_not_contains "review.md builds discussion payload with jq, not a literal" '"body": "<finding_body>"' "$GL_ADAPTER/review.md"
assert_contains "respond.md re-request removes reviewers before re-adding" '{"reviewer_ids": []}' "$GL_ADAPTER/respond.md"
# Discussions and notes leave the reviewer's state at "unreviewed"; only
# bulk_publish with reviewer_state declares the review to GitLab.
assert_contains "review.md declares reviewer state via bulk_publish" 'reviewer_state=' "$GL_ADAPTER/review.md"
assert_contains "review.md checks pending drafts before bulk_publish" 'merge_requests/<iid>/draft_notes"' "$GL_ADAPTER/review.md"
assert_contains "review.md verifies reviewer state after submit" 'merge_requests/<iid>/reviewers"' "$GL_ADAPTER/review.md"
assert_not_contains "review.md does not deny GitLab has a request-changes state" 'GitLab does not have a "Request Changes" state' "$GL_ADAPTER/review.md"
# Build step 7 compares the MR author with the current user and rewrites the
# description through Update MR; an update that sends only the title leaves
# the description describing an earlier diff.
GL_UPDATE_MR="$(mktemp)"
section_of "## Update MR (optional)" "$GL_ADAPTER/hosting.md" > "$GL_UPDATE_MR"
assert_contains "hosting.md existing-MR check reads author and description" "author_id: .author.id" "$GL_ADAPTER/hosting.md"
# jq builds an object of nulls from `null | {iid}`, so without the guard an
# empty MR list never reads as "no MR exists".
assert_contains "hosting.md existing-MR check yields null for no MR" "if . == null then null else" "$GL_ADAPTER/hosting.md"
assert_contains "hosting.md update sends the description" '--form-string "description=$DESC"' "$GL_UPDATE_MR"
# A missing body file leaves DESC empty, and the PUT would erase the description.
assert_contains "hosting.md update refuses an empty description" '[ -n "$DESC" ] &&' "$GL_UPDATE_MR"

# ── Section: Incremental re-review ───────────────────────
# From round 2 on, review reads the head the previous round covered from a
# hidden marker and reviews only what bin/review-delta reports.

echo ""
echo "=== Incremental re-review ==="

assert_dir_in_list "README example has code_review.incremental" "code_review.incremental" "$(yaml_key_paths "$README" '^## Project Configuration')"
assert_contains "schema validates code_review.incremental as a boolean" "\`code_review.incremental\` must be a boolean" "$SCHEMA"
# bin/review-delta is the first script the plugin runs with python3 at review time.
assert_contains "README prerequisites list python3" "**python3**" <(sed -n '/^## Prerequisites/,/^## /p' "$README")

for adapter in "$GH_ADAPTER" "$GL_ADAPTER"; do
    assert_contains "$(basename "$adapter") review.md fetches the reviewed head" "## Fetch Reviewed Head" "$adapter/review.md"
    assert_contains "$(basename "$adapter") review.md reads the marker" "flowyeah:reviewed-head" "$adapter/review.md"
done
# Thread replies create empty-body reviews whose commit_id is the head at reply time.
assert_contains "GitHub reviewed head ignores reviews without the marker" "empty body" "$GH_ADAPTER/review.md"
# GitLab rewrites position.head_sha of old notes as the MR advances.
assert_contains "GitLab reviewed head does not trust position.head_sha" "rewrites" "$GL_ADAPTER/review.md"
assert_contains "GitHub Fetch PR reports the head SHA" "headRefOid" "$GH_ADAPTER/review.md"
# gh pr view --json files stops at 100 files without an error, and gh pr diff refuses a PR above 300.
assert_contains "GitHub changed files list is paginated" "gh api --paginate repos/{owner}/{repo}/pulls/<number>/files" "$GH_ADAPTER/review.md"
assert_not_contains "GitHub changed files list does not stop at 100" "--json files" "$GH_ADAPTER/review.md"
assert_contains "GitHub review reads the diff of a PR above 300 files" "HTTP 406" "$GH_ADAPTER/review.md"
assert_contains "review allows the diff the adapter names when the host refuses it" "the one case where the host refuses the diff" "$REVIEW_SKILL"

assert_contains "review takes --full" "--full" "$REVIEW_SKILL"
assert_contains "review reads code_review.incremental" "code_review.incremental" "$REVIEW_SKILL"
assert_contains "review chooses the target in its own step" "2.9 Choose the Review Target" "$REVIEW_SKILL"
assert_contains "review runs bin/review-delta" "bin/review-delta" "$REVIEW_SKILL"
assert_contains "review state records the pinned head" "Head: " "$REVIEW_SKILL"
assert_contains "review state records the scope" "Scope: <full" "$REVIEW_SKILL"
assert_contains "review skips agents when the author changed nothing" "nothing new" "$REVIEW_SKILL"
assert_contains "review body carries the marker" "<!-- flowyeah:reviewed-head <Head> -->" "$REVIEW_SKILL"
# The author can push while the agents run; the marker must name what was reviewed.
assert_contains "marker uses the head pinned in step 2" "never re-read at submit time" "$REVIEW_SKILL"
# Requirements coverage is a question about the whole PR.
assert_contains "requirements validation keeps the full diff" "2b always uses the full diff" "$REVIEW_SKILL"
# --own reads the previous head in the conflict check, before step 0 overwrites the file.
assert_contains "review --own carries the head and the round series across overwrites" "Read its \`Round:\`, \`Head:\` and \`## Rounds\` section first" "$REVIEW_SKILL"
# The series that the end-of-round recommendation and step 2.8b read is written by respond, not by review.
assert_contains "respond --own records the round in review-state" "under a \`## Rounds\` section at the end of \`review-state-{N}.md\`" "$RESPOND_SKILL"
assert_contains "respond --own ends the round with a recommendation" "End the round with a recommendation" "$RESPOND_SKILL"
assert_contains "review falls back on any review-delta failure" "Any other exit" "$REVIEW_SKILL"
assert_contains "review tells agents about undone changes" "# undone since" "$REVIEW_SKILL"
assert_contains "review tells agents about the change inside a hunk" "# changed between heads" "$REVIEW_SKILL"
# Round: undercounts rounds without inline comments, so the summary line carries no number.
assert_not_contains "summary line does not number the round" "Round {n}: reviewed what changed" "$REVIEW_SKILL"
assert_contains "summary says when there was nothing to review" "nothing new to review" "$REVIEW_SKILL"
assert_not_contains "agents get the target, not the PR diff, with instructions" "alongside the PR diff and changed files" "$REVIEW_SKILL"
assert_contains "review skips the headRefOid cross-check on forks" "from a fork" "$REVIEW_SKILL"
for adapter in "$GH_ADAPTER" "$GL_ADAPTER"; do
    assert_contains "$(basename "$adapter") submit fills the marker from the pinned head" "state file's \`Head:\`" "$adapter/review.md"
done

# The author can push while a round runs: the review lands on the head the
# round pinned, not on whatever the PR/MR head is at submit time.
assert_contains "GitHub review is submitted on the pinned head" '"commit_id": "<Head>"' "$GH_ADAPTER/review.md"
assert_contains "GitLab inline positions come from the pinned head's version" 'merge_requests/<iid>/versions?per_page=100' "$GL_ADAPTER/review.md"
assert_contains "GitLab approval is pinned to the reviewed head" 'sha=<Head>' "$GL_ADAPTER/review.md"
assert_contains "GitLab approval handles a moved head" '409 Conflict' "$GL_ADAPTER/review.md"

# ── Section: Unattended runs ─────────────────────────────
# A pipeline that reviews the PR in rounds after the push needs three things:
# build pushes without stopping for approval, the PR/MR opens as a draft so
# nobody (and no CI reviewer) picks it up before the rounds end, and respond
# triages without a prompt per finding. Each one is opt-in.

echo ""
echo "=== Unattended runs ==="

APPROVAL_STEP="$(mktemp)"
CREATE_PR_STEP="$(mktemp)"
MERGE_STEP="$(mktemp)"
section_of "### 6b. Implementation Approval" "$BUILD_SKILL" > "$APPROVAL_STEP"
section_of "### 7. Create PR/MR" "$BUILD_SKILL" > "$CREATE_PR_STEP"
section_of "### 7c. Merge Decision" "$BUILD_SKILL" > "$MERGE_STEP"

# implementation.approval: never
assert_contains "schema accepts implementation.approval: never" '`always` \| `auto` \| `never`' "$SCHEMA"
assert_contains "build 6b handles never" '**`never`**' "$APPROVAL_STEP"
assert_contains "build 6b records the waived approval in state.md" "Approval: waived by config (implementation.approval: never)" "$APPROVAL_STEP"
assert_contains "build checks off 6b when approval is never" 'N/A — implementation.approval: never' "$BUILD_SKILL"
assert_contains "setup offers never" '**`never`**' "$SETUP"
assert_contains "README documents never" "always | auto | never" "$README"

# pull_requests.draft
assert_dir_in_list "schema declares pull_requests.draft" "pull_requests.draft" "$schema_keys"
assert_contains "schema validates pull_requests.draft as a boolean" "\`pull_requests.draft\` must be a boolean" "$SCHEMA"
assert_dir_in_list "setup.md generates pull_requests.draft" "pull_requests.draft" "$(yaml_key_paths "$SETUP" '^## Generate')"
assert_dir_in_list "README example has pull_requests.draft" "pull_requests.draft" "$(yaml_key_paths "$README" '^## Project Configuration')"
assert_contains "build passes draft to the adapter" '**Draft:** `pull_requests.draft`' "$CREATE_PR_STEP"
assert_contains "build does not merge a draft" "still a draft" "$MERGE_STEP"
assert_contains "github creates the PR as a draft" "--draft" "$GH_ADAPTER/hosting.md"
assert_contains "gitlab marks the MR a draft through the title" '--form-string "title=Draft: <title>"' "$GL_ADAPTER/hosting.md"
assert_contains "gitlab existing-MR check reads the draft flag" "title, description, draft, author_id" "$GL_ADAPTER/hosting.md"
# GitLab keeps the draft state in the title: an update without the prefix
# marks the MR ready.
assert_contains "gitlab update keeps the draft prefix" 'keep the `Draft: ` prefix' "$GL_UPDATE_MR"

# respond --auto
RESPOND_TRIAGE="$(mktemp)"
section_of "### 4. Interactive Triage (per-finding discussion loop)" "$RESPOND_SKILL" > "$RESPOND_TRIAGE"
assert_contains "respond usage names --auto" "flowyeah:respond [--own] [--auto] [<number>]" "$RESPOND_SKILL"
TOTAL=$((TOTAL + 1))
if grep -m1 '^description:' "$RESPOND_SKILL" | grep -qF -- "--auto"; then
    PASS=$((PASS + 1))
else
    FAIL=$((FAIL + 1))
    echo "FAIL: respond description names --auto"
fi
assert_contains "respond state records --auto" "Auto: <true" "$RESPOND_SKILL"
assert_contains "respond step 3 always runs under --auto" "Under \`--auto\` this step always runs" "$RESPOND_SKILL"
assert_contains "respond step 4 has the --auto path" "#### Under \`--auto\`" "$RESPOND_SKILL"
assert_contains "respond --auto stops on product or API contract decisions" "a product decision or an API contract" "$RESPOND_TRIAGE"
assert_contains "respond --auto settles discuss before recording" "\`discuss\` is not an outcome under \`--auto\`" "$RESPOND_TRIAGE"
assert_contains "respond --auto asks when the critique is unavailable" "critique is \`unavailable\`" "$RESPOND_TRIAGE"
assert_contains "respond --auto re-decides on crash recovery" "With \`Auto: true\`" "$RESPOND_SKILL"
assert_contains "respond --auto settles the re-surface prompt itself" "Under \`--auto\`, settle it without the prompt" "$RESPOND_SKILL"
assert_contains "README documents respond --auto" "flowyeah:respond --auto" "$README"
# Under --auto the session that rejects is the one that would implement. A
# rejection in --own mode also silences the finding in later rounds, so a
# fresh agent that never saw the verdict tries to prove it first.
assert_contains "respond --auto checks each rejection before recording it" "A rejection is checked before it is recorded" "$RESPOND_TRIAGE"
assert_contains "the adversarial agent does not see the verdict" "not the critique, its reasoning or its verdict" "$RESPOND_TRIAGE"
assert_contains "a proven finding goes to the user, not back to the session" "**Proven** → do not reject" "$RESPOND_TRIAGE"
assert_contains "respond detects an adversarial agent that edited the primary" "the agent edited the primary checkout" "$RESPOND_TRIAGE"
assert_contains "README mentions the rejection check" "before a rejection is recorded" "$README"

# Review agents run from the primary checkout and can write: without the order
# in their prompt, one edits the user's tree to test a hypothesis.
REVIEW_AGENTS_STEP="$(mktemp)"
REVIEW_SCORE_STEP="$(mktemp)"
section_of "### 3. Run Review Agents" "$REVIEW_SKILL" > "$REVIEW_AGENTS_STEP"
section_of "### 4. Score & Consolidate" "$REVIEW_SKILL" > "$REVIEW_SCORE_STEP"
assert_contains "review tells agents not to edit files or run tests" "Do not edit files or run tests in this checkout" "$REVIEW_AGENTS_STEP"
assert_contains "review verifies what agents could not prove" "comes back as a hypothesis" "$REVIEW_AGENTS_STEP"
assert_contains "review compares the primary checkout around the dispatch" "\`git status --porcelain\` of the primary checkout before dispatching" "$REVIEW_AGENTS_STEP"
assert_contains "review checks the text a finding proposes" "Text a finding proposes" "$REVIEW_SCORE_STEP"
assert_contains "respond confirms the mutation before the test runs" "check that the mutation is in the file, run the test" "$RESPOND_SKILL"
assert_contains "respond mutates with the type the code delivers" "keeps the type the code delivers" "$RESPOND_SKILL"

rm -f "$APPROVAL_STEP" "$CREATE_PR_STEP" "$MERGE_STEP" "$RESPOND_TRIAGE" "$GL_UPDATE_MR" "$REVIEW_AGENTS_STEP" "$REVIEW_SCORE_STEP"

# ── Results ──────────────────────────────────────────────

echo ""
echo "════════════════════════════════════════"
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
echo "════════════════════════════════════════"

[ "$FAIL" -eq 0 ] || exit 1
