#!/bin/bash
# Tests for bin/review-delta, the hunks an author changed between two reviewed heads.
# Run from anywhere: bash plugins/flowyeah/tests/test-review-delta.sh

set -uo pipefail

DELTA="$(cd "$(dirname "$0")/../bin" && pwd)/review-delta"
PASS=0
FAIL=0
TOTAL=0

# ── Helpers ──────────────────────────────────────────────

# A bare repo as `origin` and a clone in $ROOT/work, with four 100-line files
# on main. The bare repo serves unadvertised SHAs, as GitHub and GitLab do.
setup_repo() {
    ROOT=$(mktemp -d)
    git init -q --bare -b main "$ROOT/origin.git"
    git -C "$ROOT/origin.git" config uploadpack.allowAnySHA1InWant true
    git clone -q "$ROOT/origin.git" "$ROOT/work" 2>/dev/null
    cd "$ROOT/work"
    git checkout -q -B main
    for f in A B C D; do seq 1 100 | sed "s/^/$f/" > "$f.txt"; done
    git add . && git commit -qm base && git push -q origin main
}

teardown() {
    cd /
    rm -rf "$ROOT"
}

# Replace line "<prefix><n>" in <file> with <text>.
edit_line() {
    sed -i "s/^$2\$/$3/" "$1"
}

commit_push() {
    git commit -qam "$1"
    git push -q -f origin HEAD 2>/dev/null
    git rev-parse HEAD
}

# Round 1 of a PR touching A, B, C and D at line 50. Prints the head.
open_pr() {
    git checkout -q -b pr
    for f in A B C D; do edit_line "$f.txt" "${f}50" "${f}50 pr"; done
    commit_push "pr round 1"
}

# main moves: shifts A's lines, edits B far from the PR hunk, edits a context
# line of C's PR hunk. Leaves the PR branch checked out, rebased onto main.
move_main_and_rebase() {
    git checkout -q main
    sed -i '1i A0 main' A.txt
    edit_line B.txt B10 "B10 main"
    edit_line C.txt C48 "C48 main"
    git commit -qam "main moves" && git push -q origin main
    git checkout -q pr
    git rebase -q main
}

run_delta() {
    OUT=$("$DELTA" "$@" 2>"$ROOT/stderr")
    CODE=$?
    ERR=$(cat "$ROOT/stderr")
}

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    TOTAL=$((TOTAL + 1))
    if [ "$expected" = "$actual" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $label"
        echo "  expected: $expected"
        echo "  got: $actual"
    fi
}

assert_contains() {
    local label="$1" pattern="$2" output="$3"
    TOTAL=$((TOTAL + 1))
    if printf '%s\n' "$output" | grep -qF -- "$pattern"; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $label"
        echo "  expected to contain: $pattern"
        echo "  got: $output"
    fi
}

assert_not_contains() {
    local label="$1" pattern="$2" output="$3"
    TOTAL=$((TOTAL + 1))
    if printf '%s\n' "$output" | grep -qF -- "$pattern"; then
        FAIL=$((FAIL + 1))
        echo "FAIL: $label"
        echo "  expected NOT to contain: $pattern"
        echo "  got: $output"
    else
        PASS=$((PASS + 1))
    fi
}

# ── Scenarios ────────────────────────────────────────────

test_plain_new_commit() {
    setup_repo
    local old new
    old=$(open_pr)
    edit_line B.txt "B70" "B70 fix"
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_eq "plain commit: exit 0" 0 "$CODE"
    assert_contains "plain commit: B in target" "+++ b/B.txt" "$OUT"
    assert_contains "plain commit: the new line" "+B70 fix" "$OUT"
    assert_not_contains "plain commit: A left out" "A.txt" "$OUT"
    assert_not_contains "plain commit: round 1 line left out" "+B50 pr" "$OUT"
    assert_not_contains "plain commit: no section repeating the hunk" "# changed between heads" "$OUT"
    assert_eq "plain commit: quiet stderr" "" "$ERR"
    teardown
}

test_rebase_with_author_change() {
    setup_repo
    local old new
    old=$(open_pr)
    move_main_and_rebase
    edit_line B.txt "B50 pr" "B50 pr v2"
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_eq "rebase + change: exit 0" 0 "$CODE"
    assert_contains "rebase + change: author line" "+B50 pr v2" "$OUT"
    assert_not_contains "rebase + change: main's edit to B left out" "B10 main" "$OUT"
    assert_not_contains "rebase + change: shifted A left out" "A.txt" "$OUT"
    assert_not_contains "rebase + change: C with main's context edit left out" "C.txt" "$OUT"
    assert_not_contains "rebase + change: untouched D left out" "D.txt" "$OUT"
    assert_not_contains "rebase + change: a modified hunk is not undone" "undone since" "$OUT"
    teardown
}

test_clean_rebase() {
    setup_repo
    local old new
    old=$(open_pr)
    move_main_and_rebase
    git push -q -f origin pr 2>/dev/null
    new=$(git rev-parse HEAD)
    run_delta "$old" "$new" main
    assert_eq "clean rebase: exit 0" 0 "$CODE"
    assert_eq "clean rebase: empty target" "" "$OUT"
    teardown
}

test_file_added_in_round_2() {
    setup_repo
    local old new
    old=$(open_pr)
    printf 'E1\nE2\n' > E.txt && git add E.txt
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_contains "added file: E in target" "+++ b/E.txt" "$OUT"
    assert_contains "added file: its lines" "+E2" "$OUT"
    assert_not_contains "added file: B left out" "B.txt" "$OUT"
    teardown
}

# A file the PR creates is one hunk against the target branch, the whole file.
# Between two heads that both have it, only the author's change to it counts.
file_created_by_the_pr_then_changed() {
    local label="$1" rebase="$2" old new
    setup_repo
    git checkout -q -b pr
    seq 1 30 | sed 's/^/E/' > E.txt && git add E.txt
    old=$(commit_push "pr round 1")
    [ "$rebase" = yes ] && move_main_and_rebase
    edit_line E.txt E15 "E15 v2"
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_eq "$label: exit 0" 0 "$CODE"
    assert_contains "$label: the changed line" "+E15 v2" "$OUT"
    assert_contains "$label: the line it replaced" "-E15" "$OUT"
    assert_not_contains "$label: lines far from the change left out" "+E3" "$OUT"
    assert_not_contains "$label: nothing undone" "undone since" "$OUT"
    teardown
}

test_file_created_by_the_pr_changed_in_round_2() {
    file_created_by_the_pr_then_changed "created file" no
}

test_file_created_by_the_pr_changed_after_rebase() {
    file_created_by_the_pr_then_changed "created file + rebase" yes
}

# A block the PR adds to a file main already has stays one hunk of the PR
# patch, so a change inside it overlaps the whole block. The section under
# "# changed between heads" shows only what the author changed in it.
block_in_existing_file_then_changed() {
    local label="$1" rebase="$2" old new section
    setup_repo
    git checkout -q -b pr
    seq 1 70 | sed 's/^/N/' > "$ROOT/block" && sed -i "/^B50\$/r $ROOT/block" B.txt
    old=$(commit_push "pr round 1")
    [ "$rebase" = yes ] && move_main_and_rebase
    for n in $(seq 31 40); do edit_line B.txt "N$n" "N$n v2"; done
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    section=$(printf '%s\n' "$OUT" | sed -n '/^# changed between heads/,/^diff --git \|^# undone since/p')
    assert_eq "$label: exit 0" 0 "$CODE"
    assert_contains "$label: the block is still shown" "+N1" "$OUT"
    assert_contains "$label: section marker" "# changed between heads" "$OUT"
    assert_eq "$label: section has only the 10 changed lines" 10 "$(printf '%s\n' "$section" | grep -c '^+N')"
    assert_contains "$label: section has the change" "+N35 v2" "$section"
    assert_not_contains "$label: section leaves out the rest of the block" "N10" "$section"
    assert_not_contains "$label: main's edit to the file left out" "B10 main" "$OUT"
    teardown
}

test_block_in_existing_file_changed_in_round_2() {
    block_in_existing_file_then_changed "existing file block" no
}

test_block_in_existing_file_changed_after_rebase() {
    block_in_existing_file_then_changed "existing file block + rebase" yes
}

test_author_deletes_lines() {
    setup_repo
    local old new
    old=$(open_pr)
    sed -i '/^B80$/d' B.txt
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_contains "deleted line: B in target" "+++ b/B.txt" "$OUT"
    assert_contains "deleted line: the removal" "-B80" "$OUT"
    teardown
}

test_file_left_pr() {
    setup_repo
    local old new
    old=$(open_pr)
    edit_line B.txt "B50 pr" "B50"
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_eq "file left PR: exit 0" 0 "$CODE"
    assert_eq "file left PR: only the undone section" "# undone since" "$(printf '%s\n' "$OUT" | head -1 | cut -c1-14)"
    assert_contains "file left PR: B listed as undone" "+B50 pr" "$OUT"
    teardown
}

test_author_changes_binary() {
    setup_repo
    local old new
    git checkout -q -b pr
    printf '\x00\x01round1' > bin.dat && git add bin.dat
    old=$(commit_push "pr round 1")
    printf '\x00\x01round2' > bin.dat
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_contains "binary change: file in target" "bin.dat" "$OUT"
    teardown
}

test_author_changes_mode() {
    setup_repo
    local old new
    old=$(open_pr)
    chmod +x A.txt
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_contains "mode change: file in target" "+++ b/A.txt" "$OUT"
    assert_contains "mode change: the new mode" "new mode 100755" "$OUT"
    teardown
}

test_author_reverts_part_of_round_1() {
    setup_repo
    local old new
    git checkout -q -b pr
    edit_line B.txt B50 "B50 pr"; edit_line B.txt B70 "B70 pr"
    old=$(commit_push "pr round 1")
    edit_line B.txt "B70 pr" B70
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_eq "partial revert: exit 0" 0 "$CODE"
    assert_contains "partial revert: names what was undone" "undone since" "$OUT"
    assert_contains "partial revert: the undone line" "+B70 pr" "$OUT"
    assert_not_contains "partial revert: kept line left out" "B50 pr" "$OUT"
    teardown
}

test_file_removed_from_pr() {
    setup_repo
    local old new
    git checkout -q -b pr
    printf 'helper\n' > E.txt && git add E.txt
    edit_line A.txt A50 "A50 calls E"
    old=$(commit_push "pr round 1")
    git rm -q E.txt
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_contains "removed file: names what was undone" "undone since" "$OUT"
    assert_contains "removed file: the file" "E.txt" "$OUT"
    teardown
}

test_non_utf8_content() {
    setup_repo
    local old new
    old=$(open_pr)
    printf 'caf\xe9\n' >> B.txt
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_eq "latin-1 content: exit 0" 0 "$CODE"
    assert_contains "latin-1 content: B in target" "+++ b/B.txt" "$OUT"
    teardown
}

test_renamed_file_clean_rebase() {
    setup_repo
    local old new
    git checkout -q -b pr
    git mv A.txt Z.txt && edit_line Z.txt A50 "A50 pr"
    old=$(commit_push "pr round 1")
    git checkout -q main
    edit_line A.txt A10 "A10 main"
    git commit -qam "main moves" && git push -q origin main
    git checkout -q pr && git rebase -q main
    git push -q -f origin pr 2>/dev/null
    new=$(git rev-parse HEAD)
    run_delta "$old" "$new" main
    assert_eq "renamed file, clean rebase: empty target" "" "$OUT"
    teardown
}

test_author_deletes_first_line() {
    setup_repo
    local old new
    old=$(open_pr)
    sed -i '1d' C.txt
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_contains "first line deleted: the removal" "-C1" "$OUT"
    teardown
}

test_glob_characters_in_names() {
    setup_repo
    local old new
    git checkout -q -b pr
    printf 'x1\n' > '[i].txt'; printf 'y1\n' > i.txt; git add .
    old=$(commit_push "pr round 1")
    printf 'x2\n' >> '[i].txt'
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_contains "glob name: the changed file" "+x2" "$OUT"
    assert_not_contains "glob name: the look-alike left out" "+y1" "$OUT"
    teardown
}

test_user_git_config_ignored() {
    setup_repo
    local old new
    old=$(open_pr)
    move_main_and_rebase
    edit_line B.txt "B50 pr" "B50 pr v2"
    new=$(commit_push "pr round 2")
    git config color.ui always
    git config diff.interHunkContext 5
    run_delta "$old" "$new" main
    assert_contains "user config: author line" "+B50 pr v2" "$OUT"
    assert_not_contains "user config: no color codes" $'\e[' "$OUT"
    assert_not_contains "user config: C still left out" "C.txt" "$OUT"
    teardown
}

# Two PR hunks four lines apart; main edits a line between them. With
# diff.interHunkContext the zero-context hunks merge and main's edit lands
# inside the PR hunk.
test_user_inter_hunk_context_ignored() {
    setup_repo
    local old new
    git checkout -q -b pr
    edit_line D.txt D50 "D50 pr"; edit_line D.txt D55 "D55 pr"
    old=$(commit_push "pr round 1")
    git checkout -q main
    edit_line D.txt D52 "D52 main"
    git commit -qam "main moves" && git push -q origin main
    git checkout -q pr && git rebase -q main
    git push -q -f origin pr 2>/dev/null
    new=$(git rev-parse HEAD)
    git config diff.interHunkContext 5
    run_delta "$old" "$new" main
    assert_eq "inter-hunk context: clean rebase stays empty" "" "$OUT"
    teardown
}

test_modified_hunk_after_base_shift() {
    setup_repo
    local old new
    old=$(open_pr)
    git checkout -q main
    sed -i '1i B0 main' B.txt
    git commit -qam "main shifts B" && git push -q origin main
    git checkout -q pr && git rebase -q main
    edit_line B.txt "B50 pr" "B50 pr v2"
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_contains "shifted base: author line" "+B50 pr v2" "$OUT"
    assert_not_contains "shifted base: modified hunk is not undone" "undone since" "$OUT"
    teardown
}

test_modified_insertion() {
    setup_repo
    local old new
    git checkout -q -b pr
    sed -i '/^B30$/a new1' B.txt
    old=$(commit_push "pr round 1")
    sed -i 's/^new1$/new2/' B.txt
    new=$(commit_push "pr round 2")
    run_delta "$old" "$new" main
    assert_contains "modified insertion: new line" "+new2" "$OUT"
    assert_not_contains "modified insertion: not undone" "undone since" "$OUT"
    teardown
}

test_old_head_only_on_origin() {
    setup_repo
    local old new
    old=$(open_pr)
    move_main_and_rebase
    edit_line B.txt "B50 pr" "B50 pr v2"
    new=$(commit_push "pr round 2")
    # file:// forces the network transport: a plain path clone copies every
    # object, unreachable ones included.
    git clone -q "file://$ROOT/origin.git" "$ROOT/fresh" 2>/dev/null
    cd "$ROOT/fresh"
    assert_eq "old head fetched from origin: setup leaves it out of the fresh clone" "absent" \
        "$(git cat-file -e "$old^{commit}" 2>/dev/null && echo present || echo absent)"
    run_delta "$old" "$new" main
    assert_eq "old head fetched from origin: exit 0" 0 "$CODE"
    assert_contains "old head fetched from origin: author line" "+B50 pr v2" "$OUT"
    teardown
}

# An SSH agent waiting for the user to unlock it leaves the fetch hanging.
test_hanging_fetch_uses_local_refs() {
    setup_repo
    local old new expected started
    old=$(open_pr)
    edit_line A.txt A80 "A80 round 2"
    new=$(commit_push "round 2")
    run_delta "$old" "$new" main
    expected="$OUT"
    git remote set-url origin ssh://git@example.invalid/repo.git
    printf '#!/bin/sh\nexec sleep 8\n' > "$ROOT/hanging-ssh"
    chmod +x "$ROOT/hanging-ssh"
    started=$SECONDS
    GIT_SSH_COMMAND="$ROOT/hanging-ssh" REVIEW_DELTA_FETCH_TIMEOUT=1 run_delta "$old" "$new" main
    assert_eq "hanging fetch: exit 0" 0 "$CODE"
    assert_eq "hanging fetch: stops at the limit" "yes" "$([ $((SECONDS - started)) -lt 6 ] && echo yes || echo no)"
    assert_contains "hanging fetch: shows the author's change" "+A80 round 2" "$OUT"
    assert_eq "hanging fetch: same delta as with the fetch" "$expected" "$OUT"
    assert_contains "hanging fetch: warns about the stale target" "origin/main may be stale" "$ERR"
    teardown
}

test_unknown_old_sha() {
    setup_repo
    local new
    new=$(open_pr)
    run_delta 0000000000000000000000000000000000000000 "$new" main
    assert_eq "unknown old sha: exit 3" 3 "$CODE"
    assert_contains "unknown old sha: says which commit" "0000000000000000000000000000000000000000" "$ERR"
    teardown
}

test_rejects_option_like_arguments() {
    setup_repo
    local new
    new=$(open_pr)
    run_delta "--upload-pack=touch $ROOT/pwned" "$new" main
    assert_eq "option as old sha: exit 2" 2 "$CODE"
    assert_eq "option as old sha: nothing ran" "no" "$([ -e "$ROOT/pwned" ] && echo yes || echo no)"
    run_delta "$new" "$new" "--upload-pack=touch $ROOT/pwned"
    assert_eq "option as target branch: exit 2" 2 "$CODE"
    run_delta "abc123" "$new" main
    assert_eq "short sha: exit 2" 2 "$CODE"
    teardown
}

test_usage() {
    setup_repo
    run_delta only two
    assert_eq "usage: exit 2" 2 "$CODE"
    assert_contains "usage: prints usage" "usage: review-delta" "$ERR"
    teardown
}

test_plain_new_commit
test_rebase_with_author_change
test_clean_rebase
test_file_added_in_round_2
test_file_created_by_the_pr_changed_in_round_2
test_file_created_by_the_pr_changed_after_rebase
test_block_in_existing_file_changed_in_round_2
test_block_in_existing_file_changed_after_rebase
test_author_deletes_lines
test_file_left_pr
test_author_changes_binary
test_author_changes_mode
test_author_reverts_part_of_round_1
test_file_removed_from_pr
test_non_utf8_content
test_renamed_file_clean_rebase
test_author_deletes_first_line
test_glob_characters_in_names
test_user_git_config_ignored
test_user_inter_hunk_context_ignored
test_modified_hunk_after_base_shift
test_modified_insertion
test_old_head_only_on_origin
test_hanging_fetch_uses_local_refs
test_unknown_old_sha
test_rejects_option_like_arguments
test_usage

echo ""
echo "review-delta: $PASS/$TOTAL passed"
[ "$FAIL" -eq 0 ]
