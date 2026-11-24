#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
sync_source="${SYNC_SH_SOURCE:-$repo/sync.sh}"

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
assert_line() { grep -Fqx -- "$1" "$output" || fail "missing output: $1"; }
assert_rc() { [[ "$rc" -eq "$1" ]] || fail "$label exit $rc (expected $1)"; }

make_case() {
    label=$1
    case_dir="$scratch/$label"
    home="$case_dir/home"
    output="$case_dir/output"
    rc=0
    mkdir -p "$case_dir/repo/codex" "$case_dir/bin" "$home/.codex"
    cp "$sync_source" "$case_dir/repo/sync.sh"
    cp "$repo/codex/managed_config.toml" "$case_dir/repo/codex/managed_config.toml"
    # A Codex sync must never write the real /etc/codex/config.toml.
    cat > "$case_dir/bin/sudo" <<'SH'
#!/bin/sh
exit 1
SH
    chmod +x "$case_dir/bin/sudo"
}

make_tier() {
    mkdir -p "$home/.agents/claude" "$home/.agents/agents"
    touch "$home/.agents/claude/settings.json" "$home/.agents/agents/AGENTS.md"
}

run_sync() {
    HOME="$home" PATH="$case_dir/bin:$PATH" bash "$case_dir/repo/sync.sh" codex > "$output" 2>&1 || rc=$?
}

missing_managed() {
    make_case missing-managed
    rm "$case_dir/repo/codex/managed_config.toml"
    run_sync
    assert_rc 1
    assert_line "❌ Error: $case_dir/repo/codex/managed_config.toml does not exist"
    assert_line '❌ Error: 1 link source(s) missing'
    printf 'PASS missing-managed\n'
}

missing_skills() {
    make_case missing-skills
    make_tier
    mkdir -p "$home/old-skills"
    ln -s "$home/old-skills" "$home/.codex/skills"
    run_sync
    assert_rc 1
    assert_line "❌ Error: $home/.agents/agents/skills does not exist"
    assert_line '❌ Error: 1 link source(s) missing'
    [[ -L "$home/.codex/skills" ]] || fail 'old Codex skills symlink was removed'
    [[ "$(readlink "$home/.codex/skills")" == "$home/old-skills" ]] || fail 'old Codex skills symlink changed'
    [[ ! -e "$home/.codex/skills/shared" ]] || fail 'shared skills link was created'
    printf 'PASS missing-skills\n'
}

present_skills() {
    make_case present-skills
    make_tier
    mkdir -p "$home/.agents/agents/skills" "$home/old-skills"
    ln -s "$home/old-skills" "$home/.codex/skills"
    run_sync
    assert_rc 0
    [[ -d "$home/.codex/skills" && ! -L "$home/.codex/skills" ]] || fail 'Codex skills is not a real directory'
    [[ -L "$home/.codex/skills/shared" ]] || fail 'shared skills link missing'
    [[ "$(readlink "$home/.codex/skills/shared")" == "$home/.agents/agents/skills" ]] || fail 'shared skills link points elsewhere'
    printf 'PASS present-skills\n'
}

sudo_warning() {
    make_case sudo-warning
    run_sync
    assert_rc 0
    assert_line "⚠️  No passwordless sudo — skipping /etc/codex/config.toml. Run by hand: sudo ln -sfn $case_dir/repo/codex/managed_config.toml /etc/codex/config.toml"
    if grep -Fq 'link source(s) missing' "$output"; then
        fail 'sudo warning was counted as a missing source'
    fi
    printf 'PASS sudo-warning\n'
}

if [[ "$#" -eq 0 ]]; then
    missing_managed
    missing_skills
    present_skills
    sudo_warning
else
    for selected_case in "$@"; do
        case "$selected_case" in
            missing-managed) missing_managed ;;
            missing-skills) missing_skills ;;
            present-skills) present_skills ;;
            sudo-warning) sudo_warning ;;
            *) fail "unknown case: $selected_case" ;;
        esac
    done
fi
