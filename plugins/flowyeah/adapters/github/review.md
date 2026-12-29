# GitHub Review Adapter

Fetches pull request details and submits formal code reviews with inline comments via the GitHub API.

**Connection:** See `connection.md` for authentication.

## Identify the PR

**From a PR number:**

```bash
gh pr view <number> --json number,title,state,headRefName,baseRefName,url,headRefOid,author,additions,deletions,changedFiles,isDraft
```

**From the current branch:**

```bash
gh pr view --json number,title,state,headRefName,baseRefName,url,headRefOid,author,additions,deletions,changedFiles,isDraft
```

## Fetch Diff

```bash
gh pr diff <number>
```

Above 300 files GitHub answers HTTP 406. Then fetch the base and the head and read the diff between them, with no checkout:

```bash
git fetch origin <baseRefName> pull/<number>/head
git diff origin/<baseRefName>...<headRefOid>
```

For changed files list:

```bash
gh api --paginate repos/{owner}/{repo}/pulls/<number>/files --jq '.[].filename'
```

## Fetch Commits

```bash
gh pr view <number> --json commits --jq '.commits[] | {oid: .oid, messageHeadline: .messageHeadline}'
```

## Detect Associated Issue

**Extract issue slug from branch name:**

| Pattern | Examples |
|---------|----------|
| `(proj\|projx\|team\|web)(-[a-z]+)?-\d+` (case-insensitive) | `PROJ-123`, `proj-eng-302`, `TEAM-456` |
| Leading digits or `feat/\d+`, `fix/\d+` | `feat/42`, `42-add-pix` |

**Linear issues** (GitHub projects often use Linear):

```
mcp__plugin_linear_linear__get_issue(id: "<slug>")
```

**GitHub issues:**

```bash
gh issue view <number> --json title,body,labels,state
```

## Fetch Own Discussions

Fetch all review comments on the PR authored by the authenticated user. Used for re-review detection.

**Step 1 — Get authenticated username:**

```bash
CURRENT_USER=$(gh api user --jq '.login')
```

**Step 2 — Fetch review threads with resolution status via GraphQL:**

```bash
REPO_OWNER=$(gh repo view --json owner --jq '.owner.login')
REPO_NAME=$(gh repo view --json name --jq '.name')

gh api graphql -f query='
  query($owner: String!, $repo: String!, $number: Int!, $cursor: String) {
    repository(owner: $owner, name: $repo) {
      pullRequest(number: $number) {
        author { login }
        reviewThreads(first: 100, after: $cursor) {
          pageInfo {
            hasNextPage
            endCursor
          }
          nodes {
            isResolved
            comments(first: 1) {
              nodes {
                databaseId
                author { login }
                body
                path
                line
                createdAt
              }
            }
            lastComment: comments(last: 1) {
              nodes {
                author { login }
                reactionGroups { content viewerHasReacted }
              }
            }
          }
        }
      }
    }
  }' -f owner="$REPO_OWNER" -f repo="$REPO_NAME" -F number=<number> | \
  jq --arg user "$CURRENT_USER" '
  .data.repository.pullRequest as $pr |
  [$pr.reviewThreads.nodes[] |
   select(.comments.nodes[0].author.login == $user) |
   {
     comment_id: .comments.nodes[0].databaseId,
     resolved: .isResolved,
     accepted: (.lastComment.nodes[0] |
       .author.login == $pr.author.login and
       any(.reactionGroups[]?; .content == "THUMBS_UP" and .viewerHasReacted)),
     body: .comments.nodes[0].body,
     file: .comments.nodes[0].path,
     line: .comments.nodes[0].line,
     created_at: .comments.nodes[0].createdAt
   }]'
```

**Pagination:** if `pageInfo.hasNextPage` is `true`, repeat the query with `-f cursor=<endCursor>` and merge results. Continue until `hasNextPage` is `false`.

**Output fields:**

| Field | Description |
|-------|-------------|
| `comment_id` | Comment database ID for reference |
| `resolved` | Whether the review thread was resolved |
| `accepted` | The PR author wrote the thread's last comment and you reacted to it with 👍: you accepted the answer and left closing the thread to them. A comment the author writes after your 👍 carries no reaction of yours, so the field turns false again |
| `body` | Comment body (Conventional Comments format) |
| `file` | File path (null for general comments) |
| `line` | Line number (null for general comments) |
| `created_at` | Timestamp for ordering |

**Parsing Conventional Comments:** Extract structured data from the body:

```
Pattern: **<label> (<decoration>):** <subject>\n\n<discussion>
Example: **issue (blocking):** Race condition na criação de pagamento
```

If the body does not match Conventional Comments format, skip it (likely a manual comment, not a structured review finding).

## Fetch Reviewed Head

Return the head SHA the authenticated user's most recent flowyeah review round covered, read from the hidden marker `<!-- flowyeah:reviewed-head <sha> -->` that the review body carries. Empty output means no round left a marker.

```bash
REPO=$(gh repo view --json owner,name --jq '"\(.owner.login)/\(.name)"')

gh api --paginate "repos/${REPO}/pulls/<number>/reviews" \
  --jq ".[] | select(.user.login == \"$CURRENT_USER\")
        | (.body | capture(\"<!-- flowyeah:reviewed-head (?<sha>[0-9a-f]{40}) -->\")) as \$m
        | [.submitted_at, \$m.sha] | @tsv" \
  | sort | tail -1 | cut -f2
```

`CURRENT_USER` comes from Fetch Own Discussions, Step 1. Only reviews that carry the marker count. The review's own `commit_id` is not used: a reply in a review thread creates a review with an empty body whose `commit_id` is the head at reply time, a head no round reviewed.

## Search Recent Merged PR Feedback

Find review comments from recently merged PRs that touched the same files (recurring reviewer themes). Bounded to the last 20 merged PRs — this is context enrichment, not an exhaustive sweep:

```bash
# Merged PRs that touched a file
gh pr list --state merged --limit 20 --json number,title,files \
  --jq '[.[] | select(any(.files[]; .path == "<file_path>")) | {number, title}]'

# Review comments on one of them
gh api --paginate "repos/<owner>/<repo>/pulls/<number>/comments" \
  --jq '.[] | {user: .user.login, path: .path, body: .body}'
```

If the search yields nothing (or the repo has few merged PRs), skip this context source — degrade gracefully rather than widening the sweep.

## Submit Formal Review

GitHub supports atomic review submission — all inline comments + body + review type in a single API call.

### Single API Call

`gh api --field` sends every value as a string — it never parses JSON literals, and the endpoint rejects a string `comments` with 422. Deliver the whole payload as JSON via `--input`:

```bash
REPO=$(gh repo view --json owner,name --jq '"\(.owner.login)/\(.name)"')

gh api "repos/${REPO}/pulls/<number>/reviews" --method POST --input - <<'JSON'
{
  "commit_id": "<Head>",
  "event": "<EVENT>",
  "body": "<review_summary>",
  "comments": [
    {
      "path": "<file_path>",
      "line": <line_number>,
      "body": "<finding_body>"
    }
  ]
}
JSON
```

Finding bodies are multi-line — inside JSON strings, escape newlines as `\n` and double quotes as `\"`.

`commit_id` is the review state file's `Head:`. Without it GitHub files the review, approval included, under the PR's latest commit, which the author may have pushed while the round ran; the inline `line` numbers were computed on the `Head:` diff.

The summary ends with the review skill's `<!-- flowyeah:reviewed-head <sha> -->` marker. Fill it with the state file's `Head:`, the head pinned when the round started, not with a head SHA fetched now: the author may have pushed while the round ran.

**Event values:**
- `APPROVE` — approve the PR
- `COMMENT` — comment without approving or requesting changes
- `REQUEST_CHANGES` — request changes (blocks merge if required reviews are configured)

### Inline Comment Fields

| Field | Description |
|-------|-------------|
| `path` | File path relative to repo root |
| `line` | Line number on the **new side** of the diff |
| `body` | Comment content in Markdown |
| `start_line` | (optional) For multi-line comments, the starting line |
| `side` | (optional) `RIGHT` (default, added lines) or `LEFT` (removed lines) |

The `line` MUST be a line that appears in the diff. If the finding is about a line not in the diff, anchor it to the best available diff line — the most relevant changed line in the same file, or the file's first changed line; for a cross-cutting finding, the most relevant file's first changed hunk — and say in the body which line it actually concerns. Every finding MUST become an inline comment; never move findings to the review body (see the review skill's error-handling table).

### Important

- **ALWAYS use `gh api .../reviews`** — never use `gh pr review --comment --body` (that creates a generic timeline comment, not inline review comments)
- All inline comments are submitted atomically with the review body
- Findings without a diff-anchorable line still go inline, on the nearest anchor (see "Inline Comment Fields" above) — the review body carries only the summary

## Review Types Mapping

| Review type | GitHub event |
|-------------|-------------|
| Approve | `APPROVE` |
| Comment | `COMMENT` |
| Request Changes | `REQUEST_CHANGES` |

## Code Link Format

```
https://github.com/<owner>/<repo>/blob/<full_sha>/<path>#L<start>-L<end>
```

Detect owner/repo:

```bash
gh repo view --json owner,name --jq '"\(.owner.login)/\(.name)"'
```
