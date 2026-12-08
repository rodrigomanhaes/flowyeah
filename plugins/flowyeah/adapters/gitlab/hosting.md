# GitLab Hosting Adapter

Creates merge requests, polls CI, and merges via the GitLab API.

**Connection:** See `connection.md` for authentication and API conventions.

## Get Current User

Fetch the authenticated user's ID (needed for assignee, and to compare with the `author_id` of an existing MR):

```bash
TOKEN=$(grep "^<token_env>=" <token_source> | cut -d= -f2- | tr -d '"') && \
curl -s -H "Authorization: Bearer $TOKEN" "<url>/api/v4/user" | jq '.id'
```

Save the user ID for MR creation and issue assignment.

## Create or Reuse Merge Request

### Check for Existing MR

Before creating, check if an MR already exists for this branch:

```bash
curl -s -H "Authorization: Bearer $TOKEN" \
  "<url>/api/v4/projects/<project_id>/merge_requests?source_branch=<source_branch>&state=opened" | \
  jq '.[0] | if . == null then null else {iid, web_url, title, description, draft, author_id: .author.id} end'
```

- **Result is not null** → MR already exists. Reuse it — save `iid` and `web_url`, skip creation. `author_id`, `title` and `description` are what the build compares before rewriting the MR; `draft` is what the merge decision reads. On a draft, strip the `Draft: ` prefix from `title` before comparing: the prefix is the draft state, not part of the title the build writes (see Create MR).
- **Result is null** → no MR exists, proceed with creation.

### Create MR

**Endpoint:** `POST /projects/<project_id>/merge_requests`

**Use `--form` encoding for fixed values and `--form-string` for free text** — the title and description are user-authored markdown, and `--form` would interpret a leading `@`/`<` as a file reference (see "Multi-line or special-character values" in connection.md):

```bash
TMPDIR_FY="${TMPDIR_FY:-$(mktemp -d)}"
# write <body> to "$TMPDIR_FY/mr-body.md" first
DESC=$(cat "$TMPDIR_FY/mr-body.md")
curl -s --request POST -H "Authorization: Bearer $TOKEN" \
  --form "source_branch=<source_branch>" \
  --form "target_branch=<target_branch>" \
  --form-string "title=<title>" \
  --form-string "description=$DESC" \
  --form "remove_source_branch=<delete_source_branch>" \
  --form "assignee_id=<user_id>" \
  "<url>/api/v4/projects/<project_id>/merge_requests"
```

**Response fields:**
- `iid` — MR number (for display and linking)
- `web_url` — URL to show the user
- `pipeline.id` — pipeline ID (if CI triggered immediately)

Save `iid` and `web_url` for later steps.

**Draft.** The create endpoint has no draft attribute: GitLab marks an MR as a draft when its title starts with `Draft:` (also `[Draft]` or `(Draft)`). When draft is true, send the title with the prefix:

```bash
  --form-string "title=Draft: <title>" \
```

The response's `draft` field confirms it.

## Query MR State

Resolve whether the MR for a branch is still open, merged, or closed. Used by `flowyeah:build` when resuming an `Awaiting Merge` session and by `flowyeah:status clean` to find sessions whose work already landed.

Query by source branch without a `state` filter — the existing-MR check above filters to `opened`, which cannot distinguish "merged" from "never existed":

```bash
curl -s -w '\n%{http_code}' -H "Authorization: Bearer $TOKEN" \
  "<url>/api/v4/projects/<project_id>/merge_requests?source_branch=<source_branch>&order_by=updated_at&per_page=1" | \
  jq -r '.[0] | {iid, state, web_url}'
```

| `state` | Meaning |
|---------|---------|
| `opened` | Still awaiting merge |
| `merged` | Landed |
| `closed` | Closed without merging |
| `locked` | Merge in progress — treat as `opened` |

**An empty result is not an answer.** `[]` means "no MR for this branch", but a transport or auth failure also yields no usable JSON. Check the HTTP status appended by `-w`: only `200` makes the body meaningful. On `401`/`403`/`5xx` or a connection failure, the state is *unknown* — callers must skip the branch and say so, never infer "not merged".

## Poll CI Status

**Endpoint:** `GET /projects/<project_id>/merge_requests/<iid>/pipelines`

```bash
curl -s -H "Authorization: Bearer $TOKEN" \
  "<url>/api/v4/projects/<project_id>/merge_requests/<iid>/pipelines" | jq '.[0]'
```

**Pipeline status values:**
- `success` → CI passed, proceed
- `failed` → CI failed, investigate
- `running` / `pending` → still in progress, wait and re-poll
- `canceled` → treat as failure

**Poll interval:** 30 seconds. **Timeout:** after 10 minutes of polling, ask the user whether to keep waiting.

### Reading CI Failure Details

When pipeline status is `failed`, get the failing job logs:

**Step 1 — List jobs:**
```bash
curl -s -H "Authorization: Bearer $TOKEN" \
  "<url>/api/v4/projects/<project_id>/pipelines/<pipeline_id>/jobs" | \
  jq '.[] | select(.status == "failed") | {id, name, stage}'
```

**Step 2 — Read job trace (log):**
```bash
curl -s -H "Authorization: Bearer $TOKEN" \
  "<url>/api/v4/projects/<project_id>/jobs/<job_id>/trace"
```

Use the trace output to diagnose the failure.

## Merge

**Endpoint:** `PUT /projects/<project_id>/merge_requests/<iid>/merge`

```bash
SQUASH_MSG=$(printf '%s\n\n%s' "<MR title>" "<MR description>")
curl -s --request PUT -H "Authorization: Bearer $TOKEN" \
  --form "squash=<true if merge_strategy is squash, false otherwise>" \
  --form-string "squash_commit_message=$SQUASH_MSG" \
  --form "should_remove_source_branch=<delete_source_branch>" \
  "<url>/api/v4/projects/<project_id>/merge_requests/<iid>/merge"
```

**Squash commit message format:** `<MR title>\n\n<MR description>` — title on the first line, blank line, then the full MR description. This ensures the squash commit captures both the summary and the context rather than GitLab's default (concatenated commit messages).

**Response:** check `state` field — should be `merged`.

**Limitation:** GitLab's merge API only supports `squash` and regular merge. The `rebase` strategy is a project-level setting — it cannot be requested per merge request via API. If `merge_strategy: rebase` is set, warn the user that GitLab will use a regular merge unless the project is configured for rebase merges in GitLab settings.

Before the PUT, read the MR (`GET /projects/<project_id>/merge_requests/<iid>`) and compare its `sha` with the head the user approved. If it moved (another conversation pushed to the branch), STOP and show `git diff <approved>..<sha>`.

If merge fails (e.g., conflicts), report the error and ask the user. A `405` comes with no reason in the body: read `detailed_merge_status` from the same GET before any other write. On a project with fast-forward merges, `need_rebase` shows up on a green, conflict-free MR whenever the target branch moved; rebase and wait for the new pipeline.

## Update MR (optional)

If you need to update the MR after pushing fixes:

While the MR is a draft (`draft` in the existing-MR check), keep the `Draft: ` prefix on the new title: the title is where GitLab keeps the draft state, and a title sent without it marks the MR ready.

Title only:

```bash
curl -s --request PUT -H "Authorization: Bearer $TOKEN" \
  --form-string "title=<new_title>" \
  "<url>/api/v4/projects/<project_id>/merge_requests/<iid>"
```

Title and description, in the same Bash call that writes the body file. The guard stops the PUT when the file is missing or empty, which would otherwise erase the description:

```bash
TMPDIR_FY="${TMPDIR_FY:-$(mktemp -d)}"
# write the new body to "$TMPDIR_FY/mr-body.md" first
DESC=$(cat "$TMPDIR_FY/mr-body.md") && [ -n "$DESC" ] && \
curl -s --request PUT -H "Authorization: Bearer $TOKEN" \
  --form-string "title=<new_title>" \
  --form-string "description=$DESC" \
  "<url>/api/v4/projects/<project_id>/merge_requests/<iid>"
```

## Issue Linking

When the source was a GitLab issue, include `Closes #<issue_number>` in the MR description. GitLab auto-closes the issue on merge.

For MR title, append `(#<issue_number>)` at the end.

## Issue Assignment

When an issue is associated with this MR (either from the source or created via `issues.create_when_missing`), assign the issue to the current user:

```bash
curl -s --request PUT -H "Authorization: Bearer $TOKEN" \
  --form "assignee_ids[]=<user_id>" \
  "<url>/api/v4/projects/<project_id>/issues/<issue_number>"
```
