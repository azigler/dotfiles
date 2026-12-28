#!/usr/bin/env bash
# Install the artifacts listed in ubuntu.setup.tsv. download.sh also uses this
# file for the pinned, noninteractive provisioning path for shell plugins.

load_pin() {
    local row
    row=$(awk -F '\t' -v name="$1" '
        $1 == name { print; count++ }
        END { if (count != 1) exit 1 }
    ' "$root/ubuntu.setup.tsv")
    IFS=$'\t' read -r name version method targets amd_url amd_sha arm_url arm_sha <<< "$row"
    url=$amd_url
    digest=$amd_sha
    if [ "$arch" = arm64 ] && [ "$arm_url" != - ]; then
        url=$arm_url
        digest=$arm_sha
    fi
}

fetch_pin() {
    if [[ "$url" != https://* || ! "$digest" =~ ^[0-9a-f]{64}$ ]]; then
        printf 'Invalid URL or SHA256 for %s\n' "$name" >&2
        return 1
    fi
    archive="$cache/$digest/${url##*/}"
    mkdir -p "${archive%/*}"
    if ! [ -f "$archive" ] || ! printf '%s  %s\n' "$digest" "$archive" | sha256sum --check --status; then
        curl -fsSL --proto '=https' --proto-redir '=https' -o "$archive" "$url"
    fi
    if ! printf '%s  %s\n' "$digest" "$archive" | sha256sum --check --status; then
        printf '%s SHA256 mismatch for %s\n' "$name" "$url" >&2
        return 1
    fi
}

link_bin() {
    local source=$1 dest="$HOME/.local/bin/$2"
    [ -x "$source" ] || { printf 'Missing executable %s\n' "$source" >&2; return 1; }
    if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$source" ]; then
        return
    fi
    ln -sfnT "$source" "$dest"
}

artifact_ready() {
    local member
    [ -f "$dest/.dotfiles-sha256" ] && [ "$(cat "$dest/.dotfiles-sha256")" = "$digest" ] || return 1
    for member in "${members[@]}"; do
        [ -x "$dest/$member" ] || return 1
    done
}

install_tool() {
    local archive
    local dest staging prefix member source rust_version
    local -a members
    load_pin "$1"
    printf '  %s %s\n' "$name" "$version"
    dest="$HOME/.local/opt/$name/$version"
    read -r -a members <<< "$targets"
    prefix=
    case "$method" in
        cargo) prefix=bin/ ;;
    esac
    for member in "${!members[@]}"; do
        members[member]="$prefix${members[member]}"
    done

    if ! artifact_ready; then
        fetch_pin
        mkdir -p "$dest"
        staging="${archive%/*}/unpacked"
        mkdir -p "$staging"
        case "$method" in
            raw) install -m 755 "$archive" "$dest/$name" ;;
            bz2)
                bzip2 -dc "$archive" > "$staging/$name"
                install -m 755 "$staging/$name" "$dest/$name"
                ;;
            tar|zip)
                if [ "$method" = zip ]; then
                    unzip -oq "$archive" -d "$staging"
                else
                    tar -xf "$archive" --no-same-owner -C "$staging"
                fi
                for member in "${members[@]}"; do
                    source=$(find "$staging" -type f -name "$member")
                    [ -f "$source" ] || { printf 'Expected one archive member named %s\n' "$member" >&2; return 1; }
                    install -m 755 "$source" "$dest/$member"
                done
                ;;
            tree) tar -xf "$archive" --no-same-owner --strip-components=1 -C "$dest" ;;
            wheel)
                unzip -oq "$archive" -d "$staging"
                source=$(find "$staging" -type f -name "$name")
                [ -f "$source" ] || { printf 'Expected a binary in %s\n' "$archive" >&2; return 1; }
                install -m 755 "$source" "$dest/$name"
                ;;
            cargo)
                rust_version=$(pin_version rust)
                tar -xf "$archive" --no-same-owner --strip-components=1 -C "$staging"
                "$HOME/.cargo/bin/cargo" "+$rust_version" install --locked --path "$staging" --root "$dest" --force
                ;;
            *) printf 'Unknown installer %s for %s\n' "$method" "$name" >&2; return 1 ;;
        esac
        for member in "${members[@]}"; do
            [ -x "$dest/$member" ] || { printf 'Missing executable %s/%s\n' "$dest" "$member" >&2; return 1; }
        done
        printf '%s\n' "$digest" > "$dest/.dotfiles-sha256"
    fi

    for member in "${members[@]}"; do
        # Leave the agent tier's active router in front of the legacy binary.
        if [ "$name" = br ] && [[ "$(readlink "$HOME/.local/bin/br" || :)" == "$HOME/.local/opt/br-router/"*/br-router ]]; then
            continue
        fi
        link_bin "$dest/$member" "${member##*/}"
    done
    case "$name" in
        bun) link_bin "$dest/bun" bunx ;;
        cursor) link_bin "$dest/cursor-agent" agent ;;
    esac
    return 0
}

install_npm_tools() {
    local lock="$root/tools/ubuntu-setup-npm-lock.json" sum dest app archive
    local -a apps=(gemini codex copilot vercel)
    sum=$(sha256sum "$lock")
    dest="$HOME/.local/opt/ubuntu-npm/${sum%% *}"
    if [ ! -f "$dest/.installed" ] ||
        [ ! -x "$dest/node_modules/.bin/gemini" ] ||
        [ ! -x "$dest/node_modules/.bin/codex" ] ||
        [ ! -x "$dest/node_modules/.bin/copilot" ] ||
        [ ! -x "$dest/node_modules/.bin/vercel" ] ||
        [ ! -x "$dest/node_modules/.bin/vc" ]; then
        mkdir -p "$dest/vendor"
        for app in "${apps[@]}"; do
            load_pin "$app"
            run "download $app $version" fetch_pin
            if ! jq -e --arg path "file:vendor/${archive##*/}"                 '.packages[""].dependencies | [.[]] | index($path) != null' "$lock" > /dev/null; then
                printf 'The npm lock does not contain the pin for %s\n' "$app" >&2
                return 1
            fi
            install -m 644 "$archive" "$dest/vendor/${archive##*/}"
        done
        run 'stage npm package lock' install -m 644 "$lock" "$dest/package-lock.json"
        jq '{private: true, dependencies: .packages[""].dependencies}' "$lock" > "$dest/package.json"
        run 'install npm tools from lock' "$HOME/.local/bin/npm" ci --prefix "$dest" --ignore-scripts --no-audit --no-fund
    fi
    for app in "${apps[@]}" vc; do
        link_bin "$dest/node_modules/.bin/$app" "$app"
    done
    if [ ! -f "$dest/.installed" ]; then
        touch "$dest/.installed"
    fi
}

pin_version() {
    awk -F '\t' -v name="$1" '$1 == name {print $2; found++} END {if (found != 1) exit 1}' "$root/ubuntu.setup.tsv"
}

vendor_pin() {
    local archive
    local dest stamp
    load_pin "$1"
    dest="$root/$targets"
    stamp="$cache/vendor/$digest"
    case "$method" in
        vendor-file)
            if [ -f "$dest" ] && printf '%s  %s\n' "$digest" "$dest" | sha256sum --check --status; then return; fi
            fetch_pin
            install -D -m 644 "$archive" "$dest"
            ;;
        vendor-tree|vendor-antigen)
            if [ -d "$dest" ] && [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$dest" ]; then return; fi
            if [ -e "$dest/.git" ]; then
                # Keep an existing checkout in place. Refuse to unpack over it.
                [ "$(git -C "$dest" rev-parse HEAD)" = "$version" ] || {
                    printf '%s has a different revision: %s\n' "$name" "$dest" >&2
                    return 1
                }
                return 0
            fi
            fetch_pin
            mkdir -p "$dest"
            if [ "$method" = vendor-antigen ]; then
                tar -xf "$archive" --no-same-owner --strip-components=2 --wildcards -C "$dest" '*/bin/antigen.zsh'
            else
                tar -xf "$archive" --no-same-owner --strip-components=1 -C "$dest"
            fi
            mkdir -p "${stamp%/*}"
            printf '%s\n' "$dest" > "$stamp"
            ;;
        *) return 1 ;;
    esac
}

check_test_machine_pins() {
    awk -F '\t' '
        BEGIN {
            count = split("go node bun ruff restic br br-legacy uv biome bd dolt agentgateway pinki gitleaks", names, " ")
            for (i = 1; i <= count; i++) check[names[i]] = 1
        }
        NR == FNR {
            if ($1 !~ /^#/) {
                version[$1] = $2
                url[$1] = $7
                sha[$1] = $8
            }
            next
        }
        $1 in check {
            pin = ($1 == "br-legacy" ? "br" : $1)
            if (++seen[$1] != 1 || version[pin] != $3 ||
                ($11 != "-" && (url[pin] != $11 || sha[pin] != $12))) {
                printf "Pin mismatch: %s\n", $1 > "/dev/stderr"
                failed = 1
            }
        }
        END {
            for (name in check) {
                if (!seen[name]) {
                    printf "Missing test machine pin: %s\n", name > "/dev/stderr"
                    failed = 1
                }
            }
            if (failed) exit 1
            printf "Matched %d test machine pins\n", count
        }
    ' "$root/ubuntu.setup.tsv" "$1"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    root=$(cd "$(dirname "$0")/.." && pwd)
    if [ "${1:-}" = --check-test-machines ]; then
        [ "$#" -eq 2 ]
        check_test_machine_pins "$2"
        exit
    fi
    cache="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/ubuntu-setup"
    arch=$(dpkg --print-architecture)
    case "${1:-}" in
        zsh) set -- ohmyzsh antigen ;;
        tmux) set -- tpm tmux-sensible tmux-pain-control tmux-resurrect tmux-continuum tmux-logging catppuccin ;;
        vim) set -- vim-plug ;;
        *) exit 2 ;;
    esac
    for vendor in "$@"; do
        printf '  Download %s\n' "$vendor"
        vendor_pin "$vendor"
    done
fi
