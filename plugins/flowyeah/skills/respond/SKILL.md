---
name: respond
description: Use when addressing review feedback on a pull request or merge request. Use --own to work through the findings from a prior review --own round. Use --auto to triage without asking.
---

# flowyeah:respond — PR/MR Review Response Pipeline

Addresses review feedback on a pull request or merge request. Fetches unresolved comments and the remarks reviewers left outside threads, evaluates them via a configurable skill, presents them for interactive triage, implements approved fixes, replies to comment threads, resolves conversations, and conditionally re-requests review.

With `--own`, the source of items swaps from unresolved PR comments to findings produced by `/flowyeah:review --own [N]`. The pipeline reads `.flowyeah/review-approved-{N}.md`, runs the same evaluation + triage + implement flow, and closes the review round by setting `Phase: Responded` on the review session. No thread replies, resolves, or re-requests are sent because the findings were never public. Multiple rounds of `review --own` → `respond --own` can iterate on the same PR without explicit finalization between rounds.

With `--auto`, in either mode, triage asks nothing for the items the session can decide: each one takes the action its evaluation recommends, and only an item that needs a product decision or that the evaluation cannot settle goes to the user. Without the flag, every item goes through the interactive triage of step 4.

Completes the PR lifecycle: `build` creates PRs, `review` evaluates them, `respond` addresses feedback.

```
flowyeah:respond [--own] [--auto] [<number>]
```

## Invariant: Primary Checkout Is Untouched

**All code mutation happens inside the worktree resolved at step 5 — the branch's existing worktree, or `.flowyeah/worktrees/<slug>/` created there.** The checkout the pipeline was invoked from (the "primary checkout") stays as the user left it. See `primary-checkout.md` at the plugin root for the read-only command table, what the rule excludes, and how `tree-guard.sh` enforces it.

This applies through the full lifecycle: steps 0-4 (config, identify, fetch, evaluate, triage) need only read-only operations against the primary checkout; steps 5-7 (worktree setup, implement, test) operate exclusively inside the worktree (`cd` into it before any code edit); steps 8-10 (push, re-request, cleanup) push from the worktree and remove it without touching the primary.

`finalize`-style cleanup is not a separate command for respond; the pipeline self-cleans at step 10. To abort mid-pipeline, remove `.flowyeah/respond-state-{N}.md` and `.flowyeah/respond-decisions-{N}.md` manually (or use `/flowyeah:status clean`).

## Argument Parsing

The `--own` and `--auto` flags may appear in any position, together or alone. The positional argument (if present) is the PR number; otherwise auto-detect from the current branch via the respond adapter.

**Run from the main checkout.** If `git rev-parse --show-toplevel` contains `.flowyeah/worktrees/` or `.flowyeah/review-worktrees/`, STOP: "Run respond from the main checkout" — session files written inside a worktree are invisible to session-inject and tree-guard on the primary. Steps 5-7 `cd` into the worktree themselves.

In `--own` mode:
- Platform-specific fetch (step 2 normal path) is replaced by reading the findings file.
- Thread reply, thread resolve, and re-request-review steps are skipped (no public threads exist for self-findings).
- Cleanup marks the linked review session as `Phase: Responded` instead of leaving it alone.

In `--auto` mode:
- Step 3 always runs, so every item has a recommendation.
- Step 4 decides from the recommendations (see "Under `--auto`" in step 4) and the step 6 re-surface check settles itself; both still stop for the items they cannot decide.

## Pipeline

```dot
digraph respond {
    rankdir=TB;
    node [shape=box];

    validate [label="0. Validate Config\n(keys, adapters, auth)"];
    identify [label="1. Identify PR/MR"];
    fetch [label="2. Fetch Review Comments"];
    praise_filter [label="2.5 Praise Filter" shape=diamond];
    evaluate [label="3. Evaluate Comments\n(skill and/or instructions)" style=dashed];
    triage [label="4. Interactive Triage\n(--auto: decided from step 3)"];
    worktree [label="5. Setup Worktree" shape=diamond];
    implement [label="6. Implement Fixes"];
    test [label="7. Test" shape=diamond];
    push_reply [label="8. Push & Reply"];
    rerequest [label="9. Re-request Review"];
    cleanup [label="10. Cleanup Worktree"];

    validate -> identify -> fetch -> praise_filter -> evaluate -> triage;
    praise_filter -> push_reply [label="all praise\n(normal mode)" style=dashed];
    triage -> worktree [label="implement items"];
    triage -> push_reply [label="replies only\nskip 5-7"];
    worktree -> implement -> test -> push_reply;
    push_reply -> rerequest -> cleanup;
}
```

If triage yields only replies (no code changes), skip steps 5-7 and go directly to step 8.

## Configuration

Uses `flowyeah.yml` from the project root (see `config-schema.md` at the plugin root for full schema and defaults). **If missing, load `setup.md` from the plugin root and follow its interactive setup instructions before proceeding.**

The respond skill uses:

| Key | Purpose |
|-----|---------|
| `git_host` | Determines respond adapter |
| `code_review.evaluation_skill` | Skill invoked to evaluate each comment — the *how* (optional) |
| `code_review.instructions` | Project-specific guidelines fed into comment evaluation — the *what* (optional) |
| `testing.command` | Shell command to run tests |
| `testing.scope` | `related` or `full` — scope for test runs |
| `commits.writer` | Agent or `null` for commit messages |
| `worktree.symlinks` | Paths symlinked from worktree to main checkout |
| `worktree.env` | Environment variables for worktree |
| `worktree.setup` | Commands run after worktree creation (step 5, via `worktree-lifecycle.md`) |
| `worktree.teardown` | Commands run before worktree removal (step 10, owned worktrees only) |
| `language` | Language for thread replies |

## Platform Detection

The respond adapter is determined from `git_host` in `flowyeah.yml`:

| `git_host` | Respond adapter |
|------------|-----------------|
| `github` | `adapters/github/respond.md` |
| `gitlab` | `adapters/gitlab/respond.md` |

Load the respond adapter once at the start. **If the git host adapter has no `respond.md`, STOP** — that adapter doesn't support review responses. All platform-specific operations (fetch comments and remarks, reply, resolve, acknowledge, re-request) go through the adapter. Identifying the PR/MR is the one exception: step 1 reuses the review adapter, which already returns the web URL.

## Session (Lightweight)

**Coexistence check first (normal mode):** before creating the state file, check for `.flowyeah/review-state-{N}.md`. If it exists with any phase other than `Responded`, STOP and ask: "A review session for PR #{N} is active (phase: X). Running respond concurrently on the same PR can conflict — finalize the review first?" Review and respond must not run concurrently on the same PR. (`--own` mode skips this — its preflight already requires a review session at `Phase: Delegated`.)

Create `.flowyeah/respond-state-{N}.md` for compaction resilience:

```markdown
# Current State

Type: respond
Session: <value of $CLAUDE_CODE_SESSION_ID>
Status: Responding
PR/MR: <number>
Branch: <source_branch>
Platform: <adapter>
URL: <web URL from step 1>
Comments: <count> total
Phase: <current_phase>
Worktree: <path of the worktree resolved at step 5, or "none">
WorktreeOwned: <true if respond created it, false if it already existed>
Auto: <true when --auto was passed, false otherwise>
```

`<slug>` is the branch name with `/` flattened to `-` (see `worktree-lifecycle.md`, Directory Naming) — build worktrees follow the same rule, so branch `feat/5588` maps to `feat-5588` regardless of which skill created it. `Worktree` defaults to `none` and is set by step 5 when the worktree is resolved (created or reused). `WorktreeOwned` records whether respond created the worktree itself — only owned worktrees are torn down in step 10 (normal mode); reused worktrees are left alone. Both fields are cleared back to `none`/`false` once cleanup completes. `Auto` tells a resumed session how to finish triage (see the recovery table). The hook injects them as-is on every prompt of the owning conversation so context recovery can verify worktree state.

`Session` names the conversation driving this respond: read it with `echo "$CLAUDE_CODE_SESSION_ID"`. Write it when creating the file, and rewrite it whenever this skill is invoked on an existing `respond-state-{N}.md`. The hooks act only for the conversation whose session id matches: it gets the full state and triage decisions; other conversations get nothing. In `--own` mode, updating `review-state-{N}.md` (step 10) leaves that file's `Session:` alone.

**Valid `Phase` values** (map to steps, used for crash recovery):

| Phase | Step | Recovery action |
|-------|------|-----------------|
| `Validating Config` | 0 | Re-run from start |
| `Identifying PR` | 1 | Re-run from start |
| `Fetching Comments` | 2 | Re-run from step 2 |
| `Evaluating` | 3 | Re-run from step 2 (comments lost) |
| `Interactive Triage` | 4 | Read `respond-decisions-{N}.md`, re-present any finding without a recorded decision. Decisions already recorded (including `Final critique:`) are preserved. With `Auto: true`, decide the findings without a recorded decision as step 4's `--auto` path does, and re-present only the ones it hands to the user. |
| `Setting Up Worktree` | 5 | Read `respond-decisions-{N}.md`, retry worktree setup |
| `Implementing` | 6 | Read `respond-decisions-{N}.md`. For each `Action: implement` entry, check `git log` in the worktree for a commit whose subject references the finding (file + subject). Resume from the first implement decision with no corresponding commit. Re-apply the re-surface safety net on remaining pending decisions. |
| `Testing` | 7 | Re-run tests |
| `Pushing & Replying` | 8 | Check which threads already have replies and which remarks already have your answer or reaction, continue with remaining |
| `Re-requesting Review` | 9 | Check if re-request was sent, retry if not |
| `Cleaning Up Worktree` | 10 | In `--own` mode, check `review-state-{N}.md`'s phase — if not yet `Responded`, re-apply step 10. In normal mode, check if the worktree still exists and retry removal. Always verify respond state files are gone before declaring the session clean. |

After the user makes triage decisions (step 4), persist results to `.flowyeah/respond-decisions-{N}.md`:

```markdown
# Triage Decisions

## Comment 1
- Thread: <thread_id>
- File: app/services/payment_service.rb:42
- Confidence: —
- Action: implement
- Final critique:
    Assessment: agree
    Reasoning: null pointer possible when OAuth skips email scope
    Recommendation: implement

## Comment 2
- Thread: <thread_id>
- File: (general)
- Confidence: —
- Action: reject
- Final critique:
    Assessment: disagree
    Reasoning: single implementation, YAGNI applies
    Recommendation: reject

## Comment 3
- Thread: <thread_id>
- File: app/controllers/api/v1/payments_controller.rb:18
- Confidence: —
- Action: discuss
- Reply: Good point, but the validation happens upstream in the service layer — see PaymentValidator#call
- Final critique:
    Assessment: needs-clarification
    Reasoning: behaviour depends on which layer owns validation
    Recommendation: discuss
```

This file ensures that if compaction or a crash interrupts after triage, decisions are recoverable.

Respond sessions use `respond-state-{N}.md` (not `state.md`) so they never interfere with build sessions in worktrees. Respond and build sessions can coexist (different PRs). Respond and review sessions should not coexist for the same PR.

Update `respond-state-{N}.md` after each phase transition. The hook injection ensures state survives compaction.

Both `respond-state-{N}.md` and `respond-decisions-{N}.md` are removed in step 10 (cleanup).

### Cross-Round Persistence: `own-rejections-{N}.md`

Only used in `--own` mode. This file is **long-lived** — it survives across `review --own` / `respond --own` rounds and is removed only by `/flowyeah:review finalize {N}`. Its purpose: record findings the author rejected with reasoning so the next round's review agents do not re-flag the same concerns.

Path: `.flowyeah/own-rejections-{N}.md` (at the main checkout, never inside a worktree).

Schema:

```markdown
# Previously Rejected Findings (PR #{N})

## Rejection 1
- File: app/services/foo.rb:42
- Label: issue
- Confidence: 75
- Subject: Missing null check on user.email
- Rejected at: 2026-05-04T15:30:00Z
- Reasoning: |
    Field is non-nullable at the DB level (see schema.rb).
    The agent did not account for the migration in commit abc1234.

## Rejection 2
- File: (general)
- Label: suggestion
- Confidence: —
- Subject: Extract validation into a service object
- Rejected at: 2026-05-04T18:12:00Z
- Reasoning: |
    YAGNI — single call site, premature abstraction.
```

**Field semantics:**

| Field | Required | Source |
|-------|----------|--------|
| `File:` | yes | Copied from the matching entry in `respond-decisions-{N}.md`. Use `(general)` for findings without `file:line`. |
| `Label:` | yes | Conventional Comments label from the original finding, with decorations preserved (e.g., `issue (blocking)`, `suggestion (non-blocking)`). Mirrors the format used in `review-approved-{N}.md` and `respond-decisions-{N}.md`. |
| `Confidence:` | yes | The finding's confidence score, copied from `respond-decisions-{N}.md`. Write `—` when the source carries none — reviewer comments in normal mode have no score, and findings persisted before the field existed have none either. Recorded so that rejection rate can be read against the score the review assigned: a band that is rejected as often as it is kept is a band that is not earning its place. |
| `Subject:` | yes | The first non-empty line of the original finding body, stripped of label prefix. Used as the dedup key together with `File:`. |
| `Rejected at:` | yes | ISO 8601 UTC timestamp at the moment cleanup ran. |
| `Reasoning:` | yes | Multi-line block (literal `|` YAML scalar). Copied from the `Final critique:` block of the matching `respond-decisions-{N}.md` entry — specifically the `Reasoning:` sub-field. If the user rejected without discussion, the round-1 critique reasoning is what lands here. |

**Dedup key:** `(File, Subject)`. Two entries with the same key must not coexist; the later write replaces the earlier one (and updates `Rejected at:`).

**Lifecycle:** `own-rejections-{N}.md` is written by `respond --own` step 10, read by `review --own` step 2.8a, and removed by `review finalize {N}`.
Specifically, `own-rejections-{N}.md` is NOT removed by `respond --own` cleanup — only `respond-decisions-{N}.md` and `respond-state-{N}.md` are.

## Steps

### 0. Validate Configuration

Before starting, validate the loaded `flowyeah.yml`:

1. **Load schema:** read `config-schema.md` from the plugin root.
2. **Check required keys:** `git_host` must point to an adapter with `respond.md`.
3. **Check evaluation skill:** if `code_review.evaluation_skill` is present, verify the skill exists. If missing, **warn** (don't block) — proceed without it in step 3.
4. **Load review instructions:** if `code_review.instructions` is present, validate the path is relative and the file exists (per validation rules in `config-schema.md`). Read the file contents once and carry them through the pipeline. If missing or invalid, **error** (block) — this matches review's handling.
5. **Run validation rules:** execute relevant checks from the "Validation Rules" section of the schema.
6. **Detect legacy state files:** if `.flowyeah/respond-state.md` (without a PR number) exists, STOP with: *"Found legacy `.flowyeah/respond-state.md` — this file format is no longer supported. Remove it manually with `rm .flowyeah/respond-state.md .flowyeah/respond-decisions.md 2>/dev/null` and re-run."* Do not attempt to migrate.
7. **Auth verification:** verify credentials for the git host adapter.
8. **Report all issues at once** — collect validation failures and present together.

If validation fails, STOP with actionable error messages.

### 1. Identify PR/MR

If `<number>` is provided, use it. Otherwise, detect from current branch. Either way, fetch the PR/MR with the "Identify the PR" section of `adapters/<git_host>/review.md` ("Identify the MR" on GitLab).

Display PR/MR summary: title, author, branch, review state. Record the web URL the adapter returns (`url` on GitHub, `web_url` on GitLab) in the state file's `URL:` field.

### 1.5 `--own` Mode Preflight

**Skip this section if `--own` was not provided.**

Before proceeding, verify all of the following. Report every failure as STOP with the indicated message:

1. **Main checkout only:** if `git rev-parse --show-toplevel` contains `.flowyeah/worktrees/`, STOP: *"respond --own must start from the main checkout, not from inside a worktree."*
2. **Review session exists for this PR:** require `.flowyeah/review-state-{N}.md` to exist. If missing, STOP: *"No review session for PR #{N}. Run `/flowyeah:review --own {N}` first."*
3. **Review phase is Delegated:** parse the `Phase:` line from `review-state-{N}.md`.
   - If `Phase: Responded`, STOP: *"Previous round complete. Run `/flowyeah:review --own {N}` for a new round."*
   - If `Phase: Findings Delivered`, STOP: *"Review pipeline is still at the Next Action menu — return to that session and pick `Delegate`."*
   - If any other phase, STOP: *"Review for PR #{N} is mid-pipeline (Phase: X). Finalize or resume the review session first."*
4. **Findings file present:** require `.flowyeah/review-approved-{N}.md` to exist and contain at least one `## Finding ` heading. If missing or empty, STOP: *"No approved findings for PR #{N}. Run `/flowyeah:review finalize {N}` and start over."*
5. **Worktree exists for branch:** parse `Branch:` from `review-state-{N}.md` and look up its worktree as step 5 does. If none is found, STOP: *"No worktree for branch `X`. Run `/flowyeah:build` first to create one."*

On success, echo: *"Responding to <count> findings from PR #{N}."*

### 2. Fetch Review Comments

**If `--own` mode:** skip the adapter fetch. Read `.flowyeah/review-approved-{N}.md` and construct synthetic comments from it using this mapping:

| respond field | `--own` value |
|---|---|
| Reviewer name | `self (review --own)` |
| Comment body | the Conventional Comments block from the finding (`**label (decoration):** subject` plus body) |
| File path + line | from the finding's `- File:` line |
| Confidence | from the finding's `- Confidence:` line (`—` when absent — findings persisted before the field existed) |
| Source (card field) | `own review` |
| Thread ID | synthetic: `own-{N}-{index}` where index is 1-based position in the file |
| Review state | `SELF_REVIEW` |
| Conventional parse | already in format — direct parse |

Group by reviewer is trivial (all `self`). If no findings are parseable, STOP: *"review-approved-{N}.md exists but contains no parseable findings — cannot proceed."*

If parsing succeeded but zero synthetic comments result (all parsed findings were filtered out — distinct from the unparseable case above, which STOPs), the subsequent steps have nothing to do — report "No findings to respond to", remove `.flowyeah/respond-state-{N}.md` and `.flowyeah/respond-decisions-{N}.md` (if created), and exit. Do not mark `Phase: Responded` — the round didn't happen. A leftover state file would keep `tree-guard` blocking the branch indefinitely.

**Normal mode** (no `--own`): continue with the existing adapter fetch below.

Via the respond adapter, fetch all unresolved review comments/threads. For each comment capture:

- Reviewer name
- Comment body (raw text)
- File path + line (if inline)
- Thread ID (for replying/resolving)
- Link: the adapter's `url`
- Conventional Comment parsed fields (if format matches)
- Review state of reviewer's most recent review

Then, via the adapter's "Fetch Remarks Outside Threads", fetch the remarks a reviewer left outside any thread: a review body or a comment on the PR/MR. A reviewer can ask for a change there and open no thread at all, so a PR with every thread resolved can still be waiting on you. Each remark becomes one more comment in the list, with:

- Reviewer name (bots included)
- Comment body (raw text)
- File path: none, the card shows `(general)`
- Remark ID: the adapter's `subject_id` (GitLab also gives `note_id`), in place of a thread ID
- Link: the adapter's `url`
- Conventional Comment parsed fields (if format matches)
- Review state of reviewer's most recent review

When a bot's remark only repeats a finding the same bot also left in a thread of this list, attach it to that thread's entry as `Also: <url>` instead of adding an entry, and keep its Remark ID there. The card shows the link. A remark that carries anything else stays an entry of its own.

Group comments by reviewer.

**Conventional Comments parsing:** when a comment's body matches the `**<label> [decorations]:** <subject>` format, parse the label, decorations, and subject. Treat non-matching comments as free-form — they are equally valid.

If there are no unresolved threads and no remarks, report, remove `.flowyeah/respond-state-{N}.md` (and `respond-decisions-{N}.md` if created), and exit. A leftover state file would keep `tree-guard` blocking the branch indefinitely.

### 2.5 Praise Filter

Conventional Comments items with label `praise` are not actionable feedback — they recognize good work. Routing them through the per-finding `[d]/[i]/[r]` triage adds friction without value, so they are auto-handled before evaluation.

After step 2, partition the comment list into two groups:

- **Praise** — Conventional Comments parse succeeded and `label == "praise"` (decorations such as `(non-blocking)` are ignored for matching).
- **Actionable** — everything else: other labels, free-form text, or parse failures. Hedged positives without the `praise` label (e.g., "looks good?") stay actionable on purpose — they may be questions in disguise.

For each praise item, upsert a decision into `.flowyeah/respond-decisions-{N}.md` with `Action: praise-ack`. Do not invoke `evaluation_skill` and do not surface these in step 4. Pass only the actionable group forward to step 3.

A praise remark (outside a thread) gets `Action: acknowledge` instead, with no `Reply:`: it has no thread to thank in, and the reaction is the thanks.

**Schema — normal mode** (write a short `Reply:` in the language configured in `language`; the agent picks something context-appropriate, a one-line thanks is fine, echoing what the reviewer called out is better when it reads naturally):

```markdown
## Comment 4
- Thread: <thread_id>
- File: app/models/payment.rb:80
- Action: praise-ack
- Reply: Valeu! Esse refactor estava encostado há tempos.
```

**Schema — `--own` mode** (omit `Reply:` entirely — the synthetic thread has no platform-side reply target):

```markdown
## Finding 4
- Thread: own-{N}-4
- File: app/models/payment.rb:80
- Action: praise-ack
```

**Downstream handling:**

| Mode | Step 8 | Step 9 | Step 10 |
|------|--------|--------|---------|
| Normal | Post `Reply` to the thread, then resolve it. Reply-only action — counts toward the "replies only" path for re-request gating. | Treated like any reply-only thread. | No special handling. |
| `--own` | Skipped — synthetic thread has no platform counterpart. | Skipped (whole step). | Not persisted to `own-rejections-{N}.md` (praise is not a rejection). |

**Short-circuit:** if the actionable group is empty (every comment was praise), skip steps 3-7 entirely. In normal mode, go directly to step 8 to post the auto-thanks and resolve, and to acknowledge praise remarks. In `--own` mode, report "Only praise — nothing to respond to." and skip to step 10.

### 3. Evaluate Comments

Operates only on the actionable group from step 2.5 — praise has already been routed.

**Skip only if neither `code_review.evaluation_skill` nor `code_review.instructions` is configured** — present comments raw without recommendations in step 4.

Under `--auto` this step always runs, because step 4 decides from the recommendation: with neither configured, evaluate each comment inline against the codebase, verifying its claim as the branches below do.

The plug that runs depends on what is configured (`evaluation_skill` is the *how* — general method; `code_review.instructions` is the *what* — project specifics):

- **Both configured:** invoke `evaluation_skill` via the Skill tool, passing the instructions contents as additional project context.
- **Instructions only (no skill):** evaluate each comment inline against the instructions — mirroring how `review` runs "Project Review Guidelines" as a direct inline check (`review/SKILL.md`, step 3b).
- **Skill only:** invoke `evaluation_skill` via the Skill tool with no project instructions.

When instructions are present in either branch, **act** on them — do not treat them as passive text. Instructions may reference external resources (a Linear issue and sub-issue, a docs URL); resolve those using available tools (Linear access, WebFetch) to verify compliance. If a referenced resource cannot be fetched, degrade gracefully: mark that finding's assessment `unavailable` with the reason (see per-finding errors below) rather than implying compliance that was not verified.

This step runs identically in `--own` mode: the synthetic comments built during self-audit flow through the same branches.

In every branch, for each comment produce:

- **Assessment**: agree / disagree / needs-clarification
- **Reasoning**: brief technical justification (verified against codebase)
- **Recommended action**: implement / reject / discuss, or acknowledge for a remark outside a thread that asks for no change and no answer

**The finding and its fix are two claims.** A finding usually comes from an execution that proved the defect; the fix at its end is a sentence written afterwards. For every comment recommended `implement`, check the prescribed fix the way the defect was checked: run it, do not read it (the attribute it reads exists on that object, the index it names covers the filtered column, the new assertion kills a mutant). The defect rarely falls; the prescription often does. Say in `Reasoning` which part of the prescribed fix changes. When the fix is a sentence of documentation that quantifies over cases ("the other", "every", "only", "except"), checking it means listing every code path the quantifier covers, by each way that output is built, not only the case the finding names; write the paths in `Reasoning`. When they do not fit one rule, recommend the sentence without the closed count.

**Per-finding evaluation errors:** if evaluation fails for a specific comment/finding — an `evaluation_skill` error (timeout, exception, malformed output) **or** a failure resolving an external resource referenced by `code_review.instructions` (unreachable issue, failed fetch) — do not abort the entire run. Instead, mark that finding's critique as unavailable and proceed. In step 4, the per-finding UX shows:

```
┌─ Critique ───────────────────────────────────────────────
│ Assessment:  unavailable (evaluation skill error)
│ Reasoning:   <error message or "evaluation skipped">
│ Recommended: —
└─────────────────────────────────────────────────────────
```

The `[d]iscuss` option is still available — a discussion round may succeed where the initial evaluation didn't. The `[i]` and `[r]` options use pure human judgment.

### 4. Interactive Triage (per-finding discussion loop)

Present findings from the step 2.5 actionable group one at a time (praise-ack items are never triaged). For each, show the finding plus its round-1 critique (from step 3), then enter a loop until the user decides. No code is modified in this step — all decisions are recorded and implementation happens in batch during step 6.

**MANDATORY: one finding per prompt.** Do not collapse multiple findings into a single review memo, table, or batch approval form. Each finding gets its own prompt with its own `[d]/[i]/[r]` action. Persist the decision, then advance to the next finding. The one exception is the prompt for remarks that ask for nothing, below.

**Render before you ask.** The action prompt for a finding — whether the `[d]/[i]/[r]` text menu or a question-tool call — may only be issued in a response whose own visible message text already contains that finding's card and critique blocks. Before asking, check your output for the `═══` card header and for the code fence wrapping it; if either is missing, render the card first. A decision prompt without the card on screen asks the user to judge a finding they cannot see.

**Link above each card.** Right above every card, and above the block of remarks that ask for nothing, go two lines: `PR #{N}: {title}` (`MR !{N}` on GitLab), then the web URL from the state file's `URL:` field, so the user can open the diff while judging the finding. When the item has a link (a thread comment or a remark outside a thread), a third line follows: `Comment: <url>`, so the user can open the conversation itself, and then one `Also: <url>` line per remark attached to the thread at step 2. Findings from `--own` have no link and skip it. Findings come one per message, so a link shown only once scrolls away by the third card. Print the URL bare, outside the code fence, where the terminal makes it clickable. This applies on every presentation, including a re-presentation after crash recovery.

#### Under `--auto`

The user passed `--auto` to hand triage over. No cards and no menus for the items the session can decide: each takes the action its step 3 critique recommends, and its decision is persisted as a user's would be (see Persistence), with the critique as `Final critique:`.

- `implement` → `Action: implement`.
- `reject` → `Action: reject`, with the critique's reasoning as the reason: in `--own` mode step 10 writes it to `own-rejections-{N}.md`; in normal mode step 8 posts it in the thread, or as the answer to a remark outside a thread.
- `acknowledge` → `Action: acknowledge`. Passing `--auto` is the user choosing to react to remarks that ask for nothing.
- `discuss` is not an outcome under `--auto`: it means the first round left something unverified. Run another evaluation round (the discussion-round contract below, with the session's own question as `user_question`) on what is missing, until it recommends implement or reject. In normal mode, a comment that asks a question and no change gets its answer instead: `Action: discuss`, with the answer in `Reply:`.

**A rejection is checked before it is recorded.** Under `--auto` the session that rejects a finding is the one that would have to implement it, and nothing downstream catches a wrong rejection: in `--own` mode `own-rejections-{N}.md` keeps later rounds from raising the finding again, and in normal mode step 8 answers the reviewer and resolves the thread. A wrong implementation has a failing run to prove (step 6) and the next review round to catch it; a wrong rejection has neither. So, before writing `Action: reject`, dispatch one fresh `general-purpose` subagent per finding the critique recommends rejecting, all in one message so they run in parallel. Give each the finding as the reviewer wrote it, the PR/MR head SHA and base branch, and the path of the primary checkout, and not the critique, its reasoning or its verdict: an agent handed the conclusion tends to return it confirmed. Its task: prove the finding holds, reading the code at the head with `git diff <base>...<head>` and `git show <head>:<file>`. Tell it: "Read-only. Do not edit files. Do not run tests." It answers proven, refuted or not provable, with the `file:line` evidence it read. A rejection the user decided (in the conversation, or in a note that carries the user's decision) is recorded without the check, with the user's reason: the check guards the rejections the session decides, and the agent would prove a finding whose premise the user's decision removes.

Record `git status --porcelain` of the primary checkout before dispatching and compare it when the agents return. A difference means the agent edited the primary checkout: report the files and stop, since that is the user's tree.

- **Refuted** or **not provable** → the rejection stands. Add the agent's answer to the `Reasoning:` of `Final critique:` in one line, so `own-rejections-{N}.md` and the thread reply carry it.
- **Proven** → do not reject, and do not settle the disagreement yourself: hand the item to the user, with the agent's evidence shown beside the critique.

Hand an item to the user when its critique is `unavailable`, when further rounds do not settle a `discuss`, or when deciding it takes a product decision or an API contract: the fix, or the refusal, would change what users or API clients see beyond what the PR/MR set out to do (a response field or status code, a parameter, an endpoint, a business rule, a text or flow on screen). Code cannot answer those, so the session does not either. Decide every other item first, then present the handed-over ones with the card, critique and menu below, one per prompt, and wait for each answer.

#### Anti-pattern (do not do this)

```
✗ WRONG — batch triage memo

Triage — 6 findings from review --own #8880

  Finding 1 · nitpick · in-scope-now
  File: …
  - Assessment: agree
  - Recommendation: implement

  Finding 2 · nitpick · in-scope-now
  …

Proposed triage: implement 1, 2, 3 · reject 4, 5, 6.
Confirmar com ok, ou d 3 / r 2 para alterar.
```

This shape is forbidden because it:
- Drops the **Finding Card** format (no `═══` header, no `┌─│└` comment box), collapsing each finding into a one-line header — the "wall of text" the card exists to prevent.
- Skips the per-finding discussion loop (no `[d]` round possible on one finding in isolation).
- Invents a `d 3` / `r 2` syntax that is not in the skill.
- Defers persistence — decisions only hit `respond-decisions-{N}.md` after bulk confirm, so a compaction mid-memo loses everything.
- Merges step 3 (evaluation output) and step 4 (interactive triage) into a single blob.

#### Remarks that ask for nothing

Bots fill a PR with remarks outside threads that ask for nothing: deploy notices, status panels, CI reports, a re-review with no new findings. A card and a prompt for each one cost the user a decision per remark when there is only one decision to make. Before the first card, gather the remarks outside threads whose round-1 critique recommends `acknowledge`. A thread comment never joins this group, nor does a remark whose critique recommends anything else or is `unavailable`. When step 3 was skipped there are no recommendations, so there is no group.

If the group has any remark, show it in one block, one line per remark with the author, the kind, the critique's reason in a few words, and the link, then ask once:

```
3 remarks outside threads ask for nothing (critique recommends acknowledge):

  1. vercel (comment) · team access notice, no change asked · <url>
  2. vercel (comment) · deploy status panel, project is not a merge check · <url>
  3. github-actions (comment) · CI failure in a spec this PR does not touch, retry passed · <url>

[a] acknowledge all  [t] triage one by one
```

- **`a`:** upsert an `Action: acknowledge` entry for every remark in the block, then present the remaining items one at a time.
- **`t`:** the remarks go back to the list in their fetched order and each gets its card and menu.

The block replaces the cards for these remarks, so it satisfies "Render before you ask" for this prompt.

#### Per-finding UX

For each item `i` in order (severity then confidence when the evaluation provides them — normal-mode reviewer comments often carry neither, in which case preserve the fetched order), render the **Finding Card** — read `finding-card.md` at the plugin root for the template and its fields; `flowyeah:review` renders the same card from the same file. Use the `Finding <i> of <N>` title line, since findings are presented one at a time here. Follow the card with a boxed critique block and the action menu:

```
<Finding Card for item i — see finding-card.md>

┌─ Critique (round 1) ─────────────────────────────────────
│ Assessment:  <agree | disagree | needs-clarification>
│ Reasoning:   <evaluation_skill's reasoning from step 3>
│ Recommended: <implement | reject | discuss>
└─────────────────────────────────────────────────────────

[d]iscuss  [i]mplement  [r]eject
>
```

Accept a single-letter action:

- **`d` — discuss:** prompt the user for a follow-up question, then dispatch an additional `evaluation_skill` round with the extended-contract input (see below). Display the revised critique. Stay in the loop, re-showing the `[d] [i] [r]` menu.
- **`i` — implement:** record the decision, move to the next finding. Do not modify code.
- **`r` — reject:** record the decision, move to the next finding.

In normal (non-`--own`) mode, the menu also shows `[s]` (discuss-with-reviewer: reply to the reviewer and mark for thread reply in step 8). In `--own` mode, only `[d] [i] [r]` are offered — there is no reviewer to reply to.

When the item is a remark outside a thread (it has a Remark ID instead of a thread ID), the card shows `File: (general)` and `Source: <author> (review body)` or `Source: <author> (comment)`, and the menu adds `[a]`:

```
[d]iscuss  [i]mplement  [r]eject  [s] reply  [a]cknowledge
```

- **`a` — acknowledge:** the remark asks for nothing (a re-review with no new findings, a deploy notice, a status note). Record `Action: acknowledge`; step 8 reacts to it with 👍 and posts nothing.

Only the user's `a`, on a card or on the block of remarks that ask for nothing, puts a reaction on someone else's remark. The agent never acknowledges a remark the user did not choose to, outside the praise rule of step 2.5, a remark attached to a thread at step 2, which follows the decision on the thread, and the `--auto` path, which the user chose by passing the flag.

#### Example discuss round

```
> d
Your counter or question:
> Check the actual isolation level — my Rails config should be READ COMMITTED.

[critique round 2...]

┌─ Critique (round 2) ─────────────────────────────────────
│ Assessment:  agree (revised)
│ Reasoning:   config/initializers/database.rb:14 sets
│              :read_committed. The race is real.
│ Recommended: implement
└─────────────────────────────────────────────────────────

[d]iscuss  [i]mplement  [r]eject
>
```

#### `evaluation_skill` contract (extended)

`evaluation_skill` is invoked twice in this skill:
1. **Step 3** (initial critique, once per finding): input `{ finding }`, output `{ assessment, reasoning, recommendation }`. This is the existing contract.
2. **Step 4** (discussion rounds, on-demand): input `{ finding, prior_rounds, user_question }` where `prior_rounds` is an ordered list of `{ assessment, reasoning, recommendation, user_question? }` entries (round 1 has no `user_question`). Output is the same shape: `{ assessment, reasoning, recommendation }`.

**Backward compatibility:** skills that only implement the round-1 contract still work — for discussion rounds, fall back to calling the skill with `{ finding }` augmented with a prose preamble summarizing prior rounds and the user's question. The result is lower-quality but functional.

#### Persistence

After every decision (implement/reject/acknowledge), upsert an entry for that finding in `.flowyeah/respond-decisions-{N}.md` — write the block if it doesn't exist, or replace the existing block for that finding. Mid-discussion (before a terminal `[i]`, `[r]`, `[a]`, or `[s]` — the `[s]` reply path persists an `Action: discuss` entry with its `Reply:`), no persistence happens: decisions are only recorded when the user commits to a terminal action. Schema:

```markdown
# Triage Decisions

## Finding 1
- Thread: own-{N}-1
- File: app/models/payment.rb:42
- Confidence: 85
- Action: implement
- Final critique:
    Assessment: agree (after round 2 discussion)
    Reasoning: race is real under READ COMMITTED isolation
    Recommendation: implement

## Finding 2
- Thread: own-{N}-2
- File: (general)
- Confidence: 40
- Action: reject
- Final critique:
    Assessment: disagree
    Reasoning: single implementation, YAGNI applies
    Recommendation: reject

## Comment 3
- Thread: <thread_id>
- File: app/controllers/api/v1/payments_controller.rb:18
- Confidence: —
- Action: discuss
- Reply: Validation lives upstream in PaymentValidator#call — see service layer
- Final critique:
    Assessment: needs-clarification
    Reasoning: behaviour depends on which layer owns validation
    Recommendation: discuss
```

`Confidence:` carries through the score captured at step 2 — the `- Confidence:` line of the finding in `--own` mode, `—` for reviewer comments in normal mode, which have none. It is written verbatim and never invented; step 10 copies it into `own-rejections-{N}.md` so rejection rate stays readable against the score the review assigned.

For normal-mode respond, `Thread:` uses the platform's real thread ID and headings use `## Comment` instead of `## Finding`. A remark outside a thread writes `Remark: <subject_id>` (plus `Note: <note_id>` on GitLab) and `Link: <url>` in place of `Thread:`, and `File: (general)`; an acknowledged one records `Action: acknowledge` with no `Final critique:` when the user chose `a` without discussing. A thread with remarks attached at step 2 adds one `- Also: <subject_id> <url>` line per remark (plus `Note: <note_id>` on GitLab), whatever its `Action:`, `praise-ack` included: step 8 reads the ID from it. The `Final critique:` block is new in both modes and stores the **last** round's assessment (after any discussion). If the user rejects without discussing, `Final critique:` mirrors the round-1 critique. The `[s]` path (normal mode only, see Per-finding UX) produces `Action: discuss` plus a `Reply:` field capturing the user's reply to post at step 8.

#### Termination

When all findings have a decision, exit the loop. Display a one-line summary:

```
Triage complete: <implement_count> implement, <reject_count> reject, <acknowledge_count> acknowledge.
```

Omit `<acknowledge_count> acknowledge` when it is zero. Under `--auto`, append `, <asked_count> decided by the user` when step 4 handed any item over.

Proceed to step 5 (setup worktree) if any decisions are `implement`. Otherwise, in `--own` mode, stop here with "No findings to implement — review round closed." and proceed directly to step 10 (cleanup). In normal mode, proceed to step 8 (push & reply) to post replies for rejected items and for `[s]`-path discussion replies, and to acknowledge remarks.

### 5. Setup Worktree

**Only if there are items marked "implement."** If all items are "reject" or "discuss", skip to step 8.

Ask git for the worktree that has the PR branch checked out — it may live anywhere, not only under `.flowyeah/worktrees/`:

```bash
git worktree list --porcelain | awk -v ref="branch refs/heads/<branch>" \
  '/^worktree /{n++; path=substr($(0), 10)} n > 1 && $(0) == ref {print path}'
```

The first entry is the primary checkout, which the invariant above keeps untouched, so the lookup skips it.

If a path comes back, reuse that worktree. Otherwise, create one (git refuses a second worktree for a branch that is already checked out, so never create without looking up first):

```bash
SLUG=$(printf '%s' "<branch>" | tr '/' '-')
git worktree add ".flowyeah/worktrees/$SLUG" <branch>
```

Then follow the **Setup** procedure from `worktree-lifecycle.md` (at the plugin root):

1. **Symlinks** — resolve `worktree.symlinks` from `flowyeah.yml`
2. **Environment** — resolve `worktree.env`, persist to `respond-state-{N}.md` under `## Worktree Env`, export, run `worktree.setup` commands

Track whether the worktree was **created** by this respond session (vs. reused) — only cleanup worktrees that respond created.

### 6. Implement Fixes

Navigate to the worktree. Read `.flowyeah/respond-decisions-{N}.md` (main checkout path) into memory — it contains all triage decisions including `Final critique:` blocks.

For each decision with `Action: implement`, in the order they appear:

1. **Read context:** file, surrounding lines, related code paths identified by the final critique. If the finding names a file the branch does not touch, check `git diff <merge-base>..HEAD -- <file>` and `git diff --numstat origin/<default_branch> -- <file>` first. Untouched by the branch but changed on the default branch means the worktree is stale: bring the default branch in (rebase when `pull_requests.rebase` is true) before editing, or the edit lands on text the merge will replace.
2. **Make the change** informed by the `Final critique:` reasoning — not just the finding's raw body. The critique may have been revised through discussion and reflects the user's latest understanding. How the change is made depends on what it touches:
   - **Behavior:** the fix changes production code. Test first: write the test that reproduces the defect, run it, and see it fail before editing the production code; then make the change and see it pass. Invoke `implementation.process_skills.tdd` when configured; run that cycle inline otherwise.
   - **Test only:** the fix adds or strengthens a test and leaves production code as it is. A new test passes on its first run, which proves nothing. Break the code the test guards (a one-line mutation), check that the mutation is in the file, run the test and see it fail, restore the code, and check with `git diff` that the mutation is gone. A mutation that replaces a value keeps the type the code delivers, or the test fails for the type and proves nothing; for a boolean or an enum, try each option.
   - **Text:** comment, file header, documentation, PR/MR description. No test.
3. **Record the proof:** add a `- Proof:` line to the finding's block in `respond-decisions-{N}.md`, after `Action:`. It starts with the kind: `- Proof: behavior: <test command and the failure it showed before the change>`, `- Proof: test-only: <the mutation and the failure it caused>`, or `- Proof: text`. A behavior or test-only finding is implemented when its block has a `Proof:` line showing a failure. Step 10 counts the round from these lines.
4. **Commit** using `commits.writer` from config. Any edit after the last green run, a refactor included, reruns the related tests before the commit. When the changed code also runs outside the test process (a script, a hook, a CLI), run it once that way too: the test process may load libraries the script does not. Commit message should reference the finding (file + subject). One commit per implemented decision is the default.

**Grouping:** when the decisions already queued for implementation naturally touch the same file or the same concern, you may group them into a single commit. Do not force grouping if it obscures intent. One-commit-per-finding is always acceptable.

#### Re-surface on conflict (safety net)

After each commit, before moving to the next implement decision, scan the remaining pending implement decisions and check for potential invalidation:

```
for later_decision in remaining_pending_implement_decisions:
    if later_decision.file == current_decision.file
       and abs(later_decision.line - current_decision.line) <= 20:
        PAUSE and present to user:
          "Fix for finding <i> changed <file> near line <line>.
           Finding <j> was also in this region (line <j_line>).
           Does its decision still hold?
           [k]eep decision  [r]e-open discussion  [s]kip finding <j>"
```

User responses:
- **`k`** — keep the existing decision, continue.
- **`r`** — re-open the discussion loop from step 4 for just that finding, then update the decision. Resume implementation from the next pending decision.
- **`s`** — change finding `<j>`'s action to `reject` and record the reason ("skipped after re-surface: superseded by finding <i>'s fix"). Continue.

Under `--auto`, settle it without the prompt: reread finding `<j>` against the code as it is now. Still holds → `k`. Already covered by finding `<i>`'s fix → `s`. Now needs a product decision or an API contract → ask the user with the prompt above.

The 20-line proximity window is a heuristic. Cross-file refactors won't trigger the safety net — that's acceptable; the user can always interrupt the implementation manually if they notice a bigger landscape shift.

#### Before closing the round
- Reread the whole document each fix touched for what the fix now contradicts: a sentence that was true before the new rule may be false after it.
- Read the fixes committed in this round against each other, not only against their own scenario: two fixes can undo each other.
- A sweep ("replace every reference to X") is checked as exhaustive with a grep before the round closes; a partial sweep leaves no symptom.
- Check pointers at the PR head and at the current default branch: a rebase can kill a path that was right in the PR.
- Before writing a date or PR number a finding gives about the history, confirm it with `git log -S`: the finding's date is the reviewer's reading, not a measurement.
- A sentence a fix wrote that describes what the code does (a doc or a comment saying a case is checked, accepted or refused) has, in the same round, a test that fails when that behavior changes. Write the test, or cut the sentence to what the existing tests already pin; otherwise the next round finds the gap the sentence opened.

#### After all implement decisions are done

Proceed to step 7 (Test). Do not push yet.

### 7. Test (if code changed)

**Only if code was changed in step 6.**

Run tests using `testing.command` and `testing.scope` from config. If tests fail, **STOP** and report failures. Do not push or reply.

### 8. Push & Reply

**In `--own` mode:**
1. Push the branch as normal.
2. **Skip thread reply entirely** — there are no threads to reply to.
3. **Skip thread resolve entirely** — there are no threads to resolve.

**In normal mode:**
1. **Push the branch** (from the worktree, if one was used)
2. **Reply to each comment thread** via the respond adapter:
   - **Implemented:** describe what was done (e.g., "Fixed — added guard clause for nil `user.email`")
   - **Rejected:** provide technical reasoning (e.g., "Single implementation — applying YAGNI here. The factory pattern would add indirection without a second consumer.")
   - **Discuss:** post the `Reply:` text (the user's, or the session's answer under `--auto`)
   - **Praise-ack (auto):** post the `Reply` recorded at step 2.5 verbatim — do not rewrite it here
3. **Resolve each thread after replying**
4. **Answer each remark outside a thread** via the respond adapter:
   - **Implemented, rejected or discussed:** post the same reply text as a new comment, through "Reply to a Remark Outside a Thread". It links the remark and mentions the author, unless the author is a bot (see the adapter). There is nothing to resolve; your comment is the answer.
   - **Acknowledged:** react to the remark through "Acknowledge a Remark". Post no comment.
   - **Attached to a thread:** the thread's reply answers it. React to the remark through "Acknowledge a Remark" so that the next round does not fetch it again, and post no comment.

### 9. Re-request Review

**In `--own` mode, skip this step entirely** — there are no external reviewers to re-request from. Proceed directly to step 10.

Re-request behavior depends on whether code was changed (steps 5-7 executed) or only replies were posted (skipped to step 8).

#### When code was changed (push happened)

Pushing new commits dismisses existing approvals (standard GitHub branch protection behavior). Re-request from **all** reviewers and notify previously-approved reviewers.

**GitHub:**

| State | Re-request? | Reason |
|-------|-------------|--------|
| `CHANGES_REQUESTED` | Yes | Reviewer blocked the PR and needs to re-evaluate |
| `COMMENTED` | Yes | Reviewer left feedback and should see the response |
| `APPROVED` | Yes | Approval was dismissed by the new push — needs re-approval |
| `DISMISSED` | No | Review was dismissed before this cycle |

**Post a PR comment** (not a thread reply) notifying previously-approved reviewers that their approval was dismissed. Mention them by username so they get a notification:

```
@reviewer1 @reviewer2 — o push de correções invalidou a aprovação anterior.
Podem re-aprovar quando conveniente? As mudanças foram: <brief summary of what changed>.
```

Write the comment in the language configured in `language` from `flowyeah.yml`.

#### When no code was changed (replies only)

No push happened, so approvals remain intact. Only re-request from reviewers with pending feedback.

**GitHub:**

| State | Re-request? | Reason |
|-------|-------------|--------|
| `CHANGES_REQUESTED` | Yes | Reviewer blocked the PR and needs to re-evaluate |
| `COMMENTED` | Yes | Reviewer left feedback and should see the response |
| `APPROVED` | No | Approval still valid — no code changed |
| `DISMISSED` | No | Review was dismissed |

**GitLab:** use presence of unresolved threads as proxy (GitLab lacks a `CHANGES_REQUESTED` state). After resolving all threads from a reviewer, re-add that reviewer to the reviewers list. When code was changed, re-add all previous reviewers.

**Acknowledged remarks are not replies.** When no code was changed, a reviewer whose only items this round were acknowledged gets no new request: a 👍 gives them nothing to re-evaluate.

Via the respond adapter.

### 10. Cleanup

Cleanup has two paths depending on mode.

#### `--own` mode

Do **not** remove the worktree — preflight item 5 required it to exist before this session. Run the items in this order — `Phase: Responded` is the completion marker crash recovery keys on, so it is written **last**; every earlier item is idempotent, so a crash mid-cleanup re-applies step 10 safely. Specifically:

1. **Persist cross-round rejections:** read `.flowyeah/respond-decisions-{N}.md` and update `.flowyeah/own-rejections-{N}.md` per the rules below. Create the rejections file (with header `# Previously Rejected Findings (PR #{N})` and a single trailing blank line) if it does not exist. The rules:
   - For each `## Finding K` block in `respond-decisions-{N}.md` with `Action: reject` — upsert a `## Rejection M` block into `own-rejections-{N}.md`. The dedup key is `(File, Subject)`. If a matching entry exists, replace it: overwrite all fields (`File`, `Label`, `Confidence`, `Subject`, `Reasoning`) with the new values derived from the matching `respond-decisions-{N}.md` entry, and set `Rejected at:` to the current timestamp. Otherwise append a new entry. `M` is the next available 1-based index after the highest existing `## Rejection` heading. (Indices are never reused after deletion; gaps in the sequence are expected and benign.) See the schema in the "Cross-Round Persistence" section above for field mapping.
   - For each `## Finding K` block with `Action: implement` — if a matching entry exists in `own-rejections-{N}.md` (same `File:` and `Subject:`), remove it. The user has overridden their previous rejection by choosing to fix the issue this round; the rejection no longer applies. If no match exists, do nothing.
   - `Action: discuss` blocks (only present in normal mode) and `Action: praise-ack` blocks are ignored — neither represents a rejection. Same for any other action value.
   - If after all updates `own-rejections-{N}.md` contains no `## Rejection ` headings (regardless of whether the `# Previously Rejected Findings` header line is present), delete the file. A header-only file is noise.
2. **Record the round:** count from `respond-decisions-{N}.md` and write one line for this round under a `## Rounds` section at the end of `review-state-{N}.md`, creating the section if absent and replacing this round's line if it is already there. Lines of earlier rounds stay as they are.

   ```
   - Round {n} (head {short Head}): {F} findings: {I} implemented ({b} behavior, {t} test-only, {x} text), {R} rejected, {U} unproven; files: {file} ({count}), ...
   ```

   `{n}` and `{Head}` come from `review-state-{N}.md`. `{F}` counts the `## Finding` blocks, `{I}` and `{R}` the blocks with `Action: implement` and `Action: reject`. `{b}`, `{t}` and `{x}` count the `Proof:` kinds. `{U}` counts the implement blocks with no `Proof:` line, or with a `behavior` or `test-only` proof that shows no failure. `files` lists each `File:` without its line number, `(general)` included, with how many findings it got.
3. **Remove the findings file:** `rm -f .flowyeah/review-approved-{N}.md` (findings are consumed).
4. **Remove respond state files:** `rm -f .flowyeah/respond-state-{N}.md .flowyeah/respond-decisions-{N}.md`. Do **not** touch `own-rejections-{N}.md` here — it persists across rounds.
5. **Update the review session state:** rewrite `.flowyeah/review-state-{N}.md` (at the main checkout path) so that `Phase:` is `Responded`. Leave all other fields and the `## Rounds` section intact. Touch the file's mtime.
6. **Do not touch** the worktree or any files inside it.

End the round with a recommendation, taken from the `## Rounds` lines by this rule:

- **Another round** when `{U}` is above 0, or when an earlier round exists and this round's `{F}` is not below the previous round's.
- **Finalize** otherwise.

```
Round {n} complete: {F} findings ({I} implemented, {R} rejected), {U} unproven.
Recommended: {command} ({reason})
Also possible: {other command}
```

`{command}` is `/flowyeah:review --own {N}` for another round and `/flowyeah:review finalize {N}` to finalize. `{reason}` states the counts that decided it: `{U} fix(es) without a failing run`, `findings did not fall: {previous F} to {F}`, `findings fell: {previous F} to {F}, every fix proven`, or, in round 1, `every fix proven`. The recommendation is the user's to take: print it and stop.

#### Normal mode (worktree created by this respond session)

Follow the **Teardown** procedure from `worktree-lifecycle.md` (at the plugin root):

1. **Run teardown commands** — read env from `respond-state-{N}.md ## Worktree Env`, export, run `worktree.teardown`
2. **Remove worktree** — `git worktree remove`

Then remove session files (`respond-state-{N}.md` and `respond-decisions-{N}.md`).

#### Normal mode (worktree already existed)

Skip worktree removal. Remove session files (`respond-state-{N}.md` and `respond-decisions-{N}.md`) only.

## Crash Recovery

If a respond session is interrupted (compaction, crash, user abort):

1. The hook injects `respond-state-{N}.md` into the next prompt
2. Resume from the last recorded phase using the recovery table above
3. If the phase was before "Interactive Triage" (step 4), re-run from that phase
4. If during or after triage, read `respond-decisions-{N}.md` to recover previously made decisions
5. If all replies were already posted and review re-requested, clean up both state files

## Comment Language

Thread replies are written in the language configured in `language` from `flowyeah.yml`. Default: `en`.

## Error Handling

| Error | Action |
|-------|--------|
| PR/MR not found | Ask user for number/URL |
| No unresolved threads and no remarks | Report and exit cleanly |
| Reaction fails | Log warning, continue (non-critical) |
| Evaluation skill not found | Warn, proceed without evaluation |
| Worktree creation fails | Report error, suggest manual resolution |
| Tests fail | Stop, report failures, don't push |
| Reply fails (401, 403, 429, 5xx) | Retry up to 2 times, then STOP and report |
| Thread resolve fails | Log warning, continue (non-critical) |
| Re-request review fails | Log warning, continue (non-critical) |

## Timing

After all steps complete (or on early exit), display a summary:

```
Respond complete — N items (M implemented, K rejected, J discussed, A acknowledged, P praise auto-acked)
  Code changes: yes/no | Tests: passed/skipped
  In --own mode: review round closed, Phase: Responded
  In normal mode: Re-request review: yes (2 reviewers) / no
```

Omit the `A acknowledged` field when `A == 0` and the `P praise auto-acked` field when `P == 0`.
