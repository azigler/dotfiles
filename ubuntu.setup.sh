#!/usr/bin/env bash
# Run from a dotfiles checkout as the login user, after sudo -v.
set -euo pipefail

step='platform'
report_exit() {
    local rc=$?
    if [ "$rc" -ne 0 ]; then
        printf 'Setup missing: %s (exit %s)\n' "$step" "$rc" >&2
    fi
}
trap report_exit EXIT

run() {
    step=$1
    shift
    printf '==> %s\n' "$step"
    "$@"
}

root=$(cd "$(dirname "$0")" && pwd -P)
cd "$root"
# shellcheck source=tools/ubuntu-setup-tools.sh
. "$root/tools/ubuntu-setup-tools.sh"
bin="$HOME/.local/bin"
cache="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/ubuntu-setup"
state="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/ubuntu-setup"
test_machine_file=/etc/estate-test-machine
export PATH="$bin:$HOME/.cargo/bin:$PATH"
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l

platform() {
    # shellcheck source=/dev/null
    . /etc/os-release
    if [ "$ID" != ubuntu ]; then
        printf 'Expected Ubuntu, got %s\n' "$ID" >&2
        return 1
    fi
    case "$VERSION_ID:$VERSION_CODENAME" in
        25.10:questing|26.04:resolute) ;;
        *) printf 'Expected Ubuntu 25.10 or 26.04, got %s\n' "$VERSION_ID" >&2; return 1 ;;
    esac
    codename=$VERSION_CODENAME
    arch=$(dpkg --print-architecture)
    case "$arch" in
        amd64|arm64) ;;
        *) printf 'Unsupported processor %s\n' "$arch" >&2; return 1 ;;
    esac
    printf '  Ubuntu %s, %s\n' "$VERSION_ID" "$arch"
}

require_full_clone() {
    local git_dirs
    git_dirs=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR \
        git rev-parse --path-format=absolute --git-dir --git-common-dir) || return
    if [ "${git_dirs%%$'\n'*}" != "${git_dirs#*$'\n'}" ]; then
        printf 'Use a full clone for Ubuntu setup. This checkout is a linked Git worktree: %s\n' "$root" >&2
        return 1
    fi
}

require_fresh_start_or_resume() {
    [ ! -f "$state/started" ] || return 0

    # Signs of a configured login account. The hostname alone is not a sign.
    local sign
    for sign in "$bin/"{agentgateway,node,npm,npx,uv,claude,br} "$HOME/.nvm/nvm.sh"; do
        if [ -e "$sign" ] || [ -L "$sign" ]; then
            printf 'Ubuntu setup refuses a machine already in use: %s (setup has no started marker)\n' "$sign" >&2
            return 1
        fi
    done
    for sign in "$HOME/"{.zshrc,.tmux.conf}; do
        if [ -L "$sign" ]; then
            printf 'Ubuntu setup refuses a machine already in use: %s (setup has no started marker)\n' "$sign" >&2
            return 1
        fi
    done
}

valid_test_machine_name() {
    local LC_ALL=C
    [[ "$1" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ && "${1,,}" != zig-computer ]]
}

read_test_machine() {
    local saved_name=
    test_machine=
    record_test_machine=0
    if [ "${SETUP_TEST_MACHINE+x}" ] && ! valid_test_machine_name "$SETUP_TEST_MACHINE"; then
        printf 'Invalid SETUP_TEST_MACHINE name (use a hostname label other than zig-computer)\n' >&2
        return 1
    fi
    if [ -e "$test_machine_file" ] || [ -L "$test_machine_file" ]; then
        # Read through the end of the file. A NUL or an extra line is invalid.
        if [ ! -f "$test_machine_file" ] || IFS= read -r -d '' saved_name < "$test_machine_file" ||
            ! valid_test_machine_name "${saved_name%$'\n'}"; then
            printf 'Invalid test machine name in %s\n' "$test_machine_file" >&2
            return 1
        fi
        test_machine=${saved_name%$'\n'}
        if [ "${SETUP_TEST_MACHINE+x}" ] && [ "$SETUP_TEST_MACHINE" != "$test_machine" ]; then
            printf 'SETUP_TEST_MACHINE differs from %s\n' "$test_machine_file" >&2
            return 1
        fi
    elif [ "${SETUP_TEST_MACHINE+x}" ]; then
        if [ -f "$state/started" ]; then
            printf 'Refusing to mark a machine with an existing setup start as a test machine\n' >&2
            return 1
        fi
        test_machine=$SETUP_TEST_MACHINE
        record_test_machine=1
    fi
}

wait_for_cloud_init() {
    # Status 2 means "done, with a complaint", which is common on cloud images.
    # A complaint of the first boot does not stop setup: each later step tests its own result.
    local rc=0
    if command -v cloud-init > /dev/null; then
        timeout 600 cloud-init status --wait </dev/null || rc=$?
        if [ "$rc" != 0 ]; then printf '  cloud-init ended with status %s, going on\n' "$rc"; fi
    fi
}

install_shell_path() {
    # Existing Bash startup files source this file even before the next login.
    if [ ! -f "$bin/env" ]; then
        cat > "$bin/env" <<'PATH_ENV'
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) export PATH="$HOME/.local/bin:$PATH" ;;
esac
PATH_ENV
    fi
}

apt_install() {
    sudo -n env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get \
        -o DPkg::Lock::Timeout=600 -o DPkg::Options::=--force-confold install -y "$@" </dev/null
}

recover_dpkg() {
    local output rc deadline=$((SECONDS + 600))
    while :; do
        if output=$(LC_ALL=C sudo -n dpkg --configure -a --force-confold </dev/null 2>&1); then
            if [ -n "$output" ]; then printf '%s\n' "$output"; fi
            return 0
        else
            rc=$?
        fi
        printf '%s\n' "$output" >&2
        case "$output" in
            *'lock was locked by another process'*|*'unable to lock'*) ;;
            *) return "$rc" ;;
        esac
        [ "$SECONDS" -lt "$deadline" ] || return "$rc"
        sleep 5
    done
}

apt_update() {
    local attempt rc
    for attempt in 1 2 3; do
        if sudo -n apt-get -o DPkg::Lock::Timeout=600 -o APT::Update::Error-Mode=any update </dev/null; then
            return 0
        else
            rc=$?
        fi
        if [ "$attempt" -lt 3 ]; then
            printf 'APT update attempt %s failed, retrying in 30 seconds\n' "$attempt" >&2
            sleep 30
        fi
    done
    return "$rc"
}

install_packages() {
    local pkg candidate
    local -a packages missing pinned
    load_pin ubuntu
    read -r -a packages <<< "$targets"
    missing=()
    for pkg in "${packages[@]}"; do
        if [ "$(dpkg-query -W -f='${Status}' "$pkg" 2>&1)" != 'install ok installed' ]; then
            missing+=("$pkg")
        fi
    done
    if [ "${#missing[@]}" -gt 0 ] ||
        [ "$(dpkg-query -W -f='${Status}' tailscale 2>&1)" != 'install ok installed' ]; then
        recover_dpkg
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
        apt_update
        pinned=()
        for pkg in "${missing[@]}"; do
            # dpkg may have finished unpacked packages during recovery.
            if [ "$(dpkg-query -W -f='${Status}' "$pkg" 2>&1)" = 'install ok installed' ]; then
                continue
            fi
            candidate=$(LC_ALL=C apt-cache policy "$pkg" | awk '$1 == "Candidate:" {print $2}')
            if [ -z "$candidate" ] || [ "$candidate" = '(none)' ]; then
                printf 'No Ubuntu archive candidate for %s\n' "$pkg" >&2
                return 1
            fi
            pinned+=("$pkg=$candidate")
        done
        if [ "${#pinned[@]}" -gt 0 ]; then apt_install "${pinned[@]}"; fi
    fi
    for pkg in "${packages[@]}"; do
        [ "$(dpkg-query -W -f='${Status}' "$pkg")" = 'install ok installed' ] || {
            printf 'Package missing or unconfigured: %s\n' "$pkg" >&2
            return 1
        }
    done
}

install_tailscale() {
    local archive installed
    local repo="deb [signed-by=/etc/apt/keyrings/tailscale.gpg] https://pkgs.tailscale.com/stable/ubuntu $codename main"
    local key=/etc/apt/keyrings/tailscale.gpg sources=/etc/apt/sources.list.d/tailscale.list
    local sources_stamp="$state/tailscale.list.sha256" write_sources=0
    if ! printf '%s\n' "$repo" | cmp -s - "$sources"; then
        require_owned_file "$sources" "$sources_stamp"
        write_sources=1
    fi
    load_pin tailscale
    if [ "$(dpkg-query -W -f='${Status}' tailscale 2>&1)" != "install ok installed" ]; then
        fetch_pin
        apt_install "$archive"
    fi
    [ "$(dpkg-query -W -f='${Status}' tailscale)" = "install ok installed" ]
    installed=$(dpkg-query -W -f='${Version}' tailscale)
    if dpkg --compare-versions "$installed" gt "$version"; then
        printf '  Keeping tailscale %s (pin %s)\n' "$installed" "$version"
    fi
    load_pin tailscale-key
    if ! [ -f "$key" ] || ! printf '%s  %s\n' "$digest" "$key" | sha256sum --check --status; then
        fetch_pin
        sudo -n install -D -m 644 "$archive" "$key"
    fi
    if [ "$write_sources" = 1 ]; then
        printf '%s\n' "$repo" | sudo -n tee "$sources" > /dev/null
        record_owned_file "$sources" "$sources_stamp"
    fi
    if ! systemctl is-enabled --quiet tailscaled.service || ! systemctl is-active --quiet tailscaled.service; then
        sudo -n systemctl enable --now tailscaled.service
    fi
}

configure_host() {
    local user account host zone linger
    local target_host=${test_machine:-zig-computer}
    user=$(id -un)
    host=$(hostname -s)
    zone=$(timedatectl show --property=Timezone --value)
    linger=$(loginctl show-user "$user" --property=Linger --value) || linger=
    if [ "$host" != "$target_host" ]; then
        sudo -n hostnamectl set-hostname "$target_host"
    fi
    if [ "$zone" != America/Los_Angeles ]; then
        sudo -n timedatectl set-timezone America/Los_Angeles
    fi
    if [ "$linger" != yes ]; then
        sudo -n loginctl enable-linger "$user"
    fi
    account=$(getent passwd "$user")
    if [ "${account##*:}" != /usr/bin/zsh ]; then
        sudo -n chsh -s /usr/bin/zsh "$user"
    fi
}

install_rust() {
    local archive toolchain
    toolchain=$(pin_version rust)
    if [ ! -x "$HOME/.cargo/bin/rustup" ]; then
        load_pin rustup
        fetch_pin
        chmod u+x "$archive"
        "$archive" -y --no-modify-path --default-toolchain "$toolchain" --profile default
    fi
    if ! "$HOME/.cargo/bin/rustup" run "$toolchain" rustc --version; then
        "$HOME/.cargo/bin/rustup" toolchain install "$toolchain" --profile default --no-self-update
        "$HOME/.cargo/bin/rustup" run "$toolchain" rustc --version
    fi
}

install_router() {
    local tier=$1 installed list version newer_path newer_version
    installed=$(readlink -f "$bin/br")
    version=$(pin_version br)
    if [[ "$installed" != "$HOME/.local/opt/br-router/"*/br-router ]] && find_newer_tool br "$version"; then
        printf 'The agent tier router requires br %s.\n' "$version" >&2
        return 1
    fi
    list="$tier/agents/lib/beads-migrated.tsv"
    if [[ "$installed" == "$HOME/.local/opt/br-router/"*/br-router ]] &&
        cmp -s "$tier/agents/bin/br-router" "$installed" &&
        cmp -s "$tier/agents/bin/br-router-bd.py" "${installed%/*}/br-router-bd.py" &&
        [ "$(cat "${installed%/*}/br-router.conf")" = "list=$list" ] &&
        [ "$("$bin/br" --version)" = "$("$HOME/.local/opt/br/$version/br" --version)" ]; then
        return
    fi
    "$tier/agents/bin/br-router-install.sh" --list "$list"
}

install_tier_system_files() {
    local dir=$1 src dest unit sum reload=0
    local journal=/etc/systemd/journald.conf.d/99-zig-caps.conf
    local journal_stamp="$cache/journald.sha256"
    src="$dir/99-zig-caps.journald.conf"
    if [ -f "$src" ]; then
        sum=$(sha256sum "$src")
        sum=${sum%% *}
        if ! cmp -s "$src" "$journal"; then
            printf 'pending %s\n' "$sum" > "$journal_stamp"
            sudo -n install -D -m 644 "$src" "$journal"
        fi
        if [ -f "$journal_stamp" ] && [ "$(cat "$journal_stamp")" = "pending $sum" ]; then
            sudo -n systemctl restart systemd-journald
            printf '%s\n' "$sum" > "$journal_stamp"
        fi
    fi
    if [ -f "$dir/user-manager-revive.sh" ]; then
        src="$dir/user-manager-revive.sh"
        dest=/usr/local/libexec/user-manager-revive
        if ! cmp -s "$src" "$dest"; then
            sudo -n install -D -m 755 "$src" "$dest"
        fi
        for unit in user-manager-revive.service user-manager-revive.timer; do
            dest="/etc/systemd/system/$unit"
            if ! cmp -s "$dir/$unit" "$dest"; then
                sudo -n install -m 644 "$dir/$unit" "$dest"
                reload=1
            fi
        done
        if [ "$reload" = 1 ] || [ "$(systemctl show --property=NeedDaemonReload --value user-manager-revive.timer)" = yes ]; then
            sudo -n systemctl daemon-reload
        fi
        if [ -n "$test_machine" ]; then
            if systemctl is-enabled --quiet user-manager-revive.timer || systemctl is-active --quiet user-manager-revive.timer; then
                sudo -n systemctl disable --now user-manager-revive.timer
            fi
        elif ! systemctl is-enabled --quiet user-manager-revive.timer || ! systemctl is-active --quiet user-manager-revive.timer; then
            sudo -n systemctl enable --now user-manager-revive.timer
        fi
    fi
}

step='test machine check'
read_test_machine
announced_test_machine=$test_machine
if [ -n "$test_machine" ]; then
    printf 'Test machine: %s (setup keeps user-manager-revive.timer off)\n' "$test_machine"
fi

run 'platform' platform
run 'full clone check' require_full_clone
run 'fresh start check' require_fresh_start_or_resume
run 'sudo credentials (run sudo -v first)' sudo -n true
run 'cloud-init wait' wait_for_cloud_init
run 'setup state directory' mkdir -p "$state"
# Hold the lock in this shell until all steps complete.
exec 9< "$state"
run 'setup lock' flock -n 9
step='test machine check'
read_test_machine
if [ "$test_machine" != "$announced_test_machine" ]; then
    printf 'Test machine setting changed during setup startup\n' >&2
    exit 1
fi
if [ ! -f "$state/started" ]; then
    run 'fresh start check' require_fresh_start_or_resume
    if [ "$record_test_machine" = 1 ]; then
        step='record test machine'
        printf '%s\n' "$test_machine" | sudo -n install -o root -g root -m 644 /dev/stdin "$test_machine_file"
    fi
    run 'record setup start' touch "$state/started"
fi
run 'setup directories' mkdir -p "$bin" "$cache"
run 'Ubuntu packages' install_packages
run 'login shell PATH' install_shell_path
run 'host settings' configure_host
run 'Tailscale package and service' install_tailscale
tier="$HOME/.agents"
if [ -d "$tier" ]; then
    tier=$(cd "$tier" && pwd -P)
    run 'agent tier system files' install_tier_system_files "$tier/agents/scheduler"
fi

for vendor in vim tmux zsh; do
    run "vendor $vendor" bash ./download.sh "$vendor" --provision
done
for config in bash biome bun cargo claude codex copilot cursor direnv editorconfig gemini gh git ranger ripgrep ruff ssh tmux uv vim zsh; do
    run "sync $config" bash ./sync.sh "$config"
    if [ "$config" = codex ]; then
        run 'Codex managed configuration' cmp ./codex/managed_config.toml /etc/codex/config.toml
    fi
done

run 'Rust toolchain' install_rust
for tool in node go bun uv biome ruff claude cursor agentgateway agctl goose gitleaks golangci-lint restic bd dolt duckdb br bv pinki; do
    run "install $tool" install_tool "$tool"
done
run 'install npm tools' install_npm_tools

if [ -d "$tier" ]; then
    run 'br router' install_router "$tier"
fi

printf '\nManual steps in order\n'
# shellcheck disable=SC2016 # This command runs in the calling shell.
printf '%s\n' 'For this shell, run: export PATH="$HOME/.local/bin:$PATH"'
printf '%s\n' \
    '0. Provision the server and SSH in from the OVH control panel: https://www.ovh.com/manager/' \
    '1. gh auth login -p https -h github.com -w'
if [ ! -d "$tier" ]; then
    # shellcheck disable=SC2016 # Print a command for the login user.
    printf '%s\n' '2. Set AGENTS_REPO to the agent-tier repo, then run: AGENTS_REPO="${AGENTS_REPO:?set agent-tier repo}" bash ./bootstrap-agents.sh && bash ./ubuntu.setup.sh'
fi
printf '%s\n' \
    '3. CC_NO_GATEWAY=1 claude' \
    '4. sudo tailscale up (approve the new device in the Tailscale admin console)' \
    '5. gemini' \
    '6. cursor-agent login' \
    '7. codex login' \
    '8. copilot (run /login)' \
    '9. vercel login'
# The base is whole without the agent tier: the login of step 1 comes first, and
# step 2 runs this script again. So the last line is an ok that says what is next.
if [ -d "$tier" ]; then
    printf 'Setup ok\n'
else
    printf 'Base ok. Next: steps 1 and 2 above. Step 2 installs the rest.\n'
fi
