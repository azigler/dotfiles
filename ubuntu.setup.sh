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

root=$(cd "$(dirname "$0")" && pwd)
cd "$root"
# shellcheck source=tools/ubuntu-setup-tools.sh
. "$root/tools/ubuntu-setup-tools.sh"
bin="$HOME/.local/bin"
cache="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/ubuntu-setup"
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
    sudo -n env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get -o DPkg::Options::=--force-confold install -y "$@" </dev/null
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
    if [ "${#missing[@]}" -gt 0 ]; then
        sudo -n apt-get -o APT::Update::Error-Mode=any update
        pinned=()
        for pkg in "${missing[@]}"; do
            candidate=$(LC_ALL=C apt-cache policy "$pkg" | awk '$1 == "Candidate:" {print $2}')
            if [ -z "$candidate" ] || [ "$candidate" = '(none)' ]; then
                printf 'No Ubuntu archive candidate for %s\n' "$pkg" >&2
                return 1
            fi
            pinned+=("$pkg=$candidate")
        done
        apt_install "${pinned[@]}"
    fi
    for pkg in "${packages[@]}"; do
        [ "$(dpkg-query -W -f='${Status}' "$pkg")" = 'install ok installed' ] || {
            printf 'Package missing or unconfigured: %s\n' "$pkg" >&2
            return 1
        }
    done
}

install_tailscale() {
    local archive
    local repo="deb [signed-by=/etc/apt/keyrings/tailscale.gpg] https://pkgs.tailscale.com/stable/ubuntu $codename main"
    load_pin tailscale
    if [ "$(dpkg-query -W -f='${Status}' tailscale 2>&1)" != "install ok installed" ]; then
        fetch_pin
        apt_install "$archive"
    fi
    [ "$(dpkg-query -W -f='${Status}' tailscale)" = "install ok installed" ]
    load_pin tailscale-key
    local key=/etc/apt/keyrings/tailscale.gpg sources=/etc/apt/sources.list.d/tailscale.list
    if ! [ -f "$key" ] || ! printf '%s  %s\n' "$digest" "$key" | sha256sum --check --status; then
        fetch_pin
        sudo -n install -D -m 644 "$archive" "$key"
    fi
    if [ ! -f "$sources" ] || [ "$(cat "$sources")" != "$repo" ]; then
        printf '%s\n' "$repo" | sudo -n tee "$sources" > /dev/null
    fi
    if ! systemctl is-enabled --quiet tailscaled.service || ! systemctl is-active --quiet tailscaled.service; then
        sudo -n systemctl enable --now tailscaled.service
    fi
}

configure_host() {
    local user account host zone linger
    user=$(id -un)
    host=$(hostname -s)
    zone=$(timedatectl show --property=Timezone --value)
    linger=$(loginctl show-user "$user" --property=Linger --value) || linger=
    if [ "$host" != zig-computer ]; then
        sudo -n hostnamectl set-hostname zig-computer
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
        "$HOME/.cargo/bin/rustup" toolchain install "$toolchain" --profile default
        "$HOME/.cargo/bin/rustup" run "$toolchain" rustc --version
    fi
}

install_router() {
    local tier=$1 installed list version
    installed=$(readlink -f "$bin/br")
    version=$(pin_version br)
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
            sudo -n install -D -m 644 "$src" "$journal"
            sudo -n systemctl restart systemd-journald
            printf '%s\n' "$sum" > "$journal_stamp"
        elif [ ! -f "$journal_stamp" ] || [ "$(cat "$journal_stamp")" != "$sum" ]; then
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
        if ! systemctl is-enabled --quiet user-manager-revive.timer || ! systemctl is-active --quiet user-manager-revive.timer; then
            sudo -n systemctl enable --now user-manager-revive.timer
        fi
    fi
}

run 'platform' platform
run 'sudo credentials (run sudo -v first)' sudo -n true
run 'setup directory' mkdir -p "$bin" "$cache"
# Hold the lock in this shell until all steps complete.
exec 9< "$cache"
run 'setup lock' flock -n 9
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
for tool in node go bun uv biome ruff claude cursor agentgateway agctl goose gitleaks golangci-lint restic bd dolt br bv pinki; do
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
if [ -d "$tier" ]; then
    printf 'Setup ok\n'
else
    printf 'Setup missing: br router (complete step 2)\n'
fi
