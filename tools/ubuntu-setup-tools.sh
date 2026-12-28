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
        curl -fsSL --proto '=https' --proto-redir '=https' \
            --connect-timeout 15 --speed-limit 1024 --speed-time 30 \
            --max-time 600 --retry 3 --retry-max-time 600 -o "$archive" "$url"
    fi
    if ! printf '%s  %s\n' "$digest" "$archive" | sha256sum --check --status; then
        printf '%s SHA256 mismatch for %s\n' "$name" "$url" >&2
        return 1
    fi
}

link_bin() {
    local source=$1 dest="$HOME/.local/bin/$2"
    [ -x "$source" ] || { printf 'Missing executable %s\n' "$source" >&2; return 1; }
    if [ -L "$dest" ]; then
        if [ "$(readlink "$dest")" = "$source" ]; then return 0; fi
        ln -sfnT "$source" "$dest"
    elif [ -e "$dest" ]; then
        printf 'Refusing to replace %s with a symlink\n' "$dest" >&2
        return 1
    else
        ln -sT "$source" "$dest"
    fi
}

find_newer_tool() {
    local tool=$1 pin=${2#v} alternate=${3:-} candidate output actual flag=--version
    local version_pattern='(^|[^[:alnum:].])v?([0-9]+\.[0-9]+(\.[0-9]+)?(-[[:alnum:].-]+)?)'
    case "$tool" in
        go) flag=version; version_pattern='go([0-9]+\.[0-9]+(\.[0-9]+)?)' ;;
        restic) flag=version ;;
    esac
    for candidate in "$(type -P "$tool" || :)" "$alternate"; do
        [ -x "$candidate" ] || continue
        output=$("$candidate" "$flag" 2>&1) || continue
        [[ "$output" =~ $version_pattern ]] || continue
        if [ "$tool" = go ]; then actual=${BASH_REMATCH[1]}; else actual=${BASH_REMATCH[2]}; fi
        if [ "$tool" = cursor-agent ]; then
            # Cursor appends a commit hash, which has no version ordering.
            actual=${actual%%-*}
            pin=${pin%%-*}
        fi
        # Debian sorts ~ before a release. Semver prereleases sort that way too.
        if dpkg --compare-versions "${actual/-/\~}" gt "${pin/-/\~}"; then
            newer_path=$candidate newer_version=$actual
            return 0
        fi
    done
    return 1
}

require_owned_file() {
    local file=$1 stamp=$2 sum
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then return 0; fi
    if [ -f "$file" ] && [ ! -L "$file" ] && [ -f "$stamp" ]; then
        sum=$(sha256sum "$file") || return
        if [ "$sum" = "$(cat "$stamp")" ]; then return 0; fi
    fi
    printf 'Refusing to replace %s (setup did not write these contents)\n' "$file" >&2
    return 1
}

record_owned_file() {
    local file=$1 stamp=$2 sum
    sum=$(sha256sum "$file")
    mkdir -p "${stamp%/*}"
    printf '%s\n' "$sum" > "$stamp"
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
    local dest staging prefix member source rust_version main newer_path newer_version
    local -a members
    load_pin "$1"
    printf '  %s %s\n' "$name" "$version"
    dest="$HOME/.local/opt/$name/$version"
    read -r -a members <<< "$targets"
    main=${members[0]##*/}
    if find_newer_tool "$main" "$version"; then
        printf '  Keeping %s %s at %s (pin %s)\n' "$main" "$newer_version" "$newer_path" "$version"
        # Expose sibling commands from the same installation when available.
        for member in "${members[@]:1}"; do
            source="${newer_path%/*}/${member##*/}"
            if [ -x "$source" ] && [ "$source" != "$HOME/.local/bin/${member##*/}" ]; then
                link_bin "$source" "${member##*/}"
            fi
        done
        return 0
    fi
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
    local lock="$root/tools/ubuntu-setup-npm-lock.json" sum dest app archive newer_path newer_version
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
        run 'install npm tools from lock' npm ci --prefix "$dest" --ignore-scripts --no-audit --no-fund
    fi
    local vercel="$dest/node_modules/.bin/vercel"
    for app in "${apps[@]}"; do
        load_pin "$app"
        if find_newer_tool "$app" "$version" "$HOME/.bun/bin/$app"; then
            printf '  Keeping %s %s at %s (pin %s)\n' "$app" "$newer_version" "$newer_path" "$version"
            if [ "$newer_path" != "$HOME/.local/bin/$app" ]; then
                link_bin "$newer_path" "$app"
            fi
            if [ "$app" = vercel ]; then vercel=$newer_path; fi
        else
            link_bin "$dest/node_modules/.bin/$app" "$app"
        fi
    done
    if [ "$vercel" = "$dest/node_modules/.bin/vercel" ]; then
        link_bin "$dest/node_modules/.bin/vc" vc
    else
        link_bin "$vercel" vc
    fi
    if [ ! -f "$dest/.installed" ]; then
        touch "$dest/.installed"
    fi
}

pin_version() {
    awk -F '\t' -v name="$1" '$1 == name {print $2; found++} END {if (found != 1) exit 1}' "$root/ubuntu.setup.tsv"
}

vendor_pin() {
    local archive
    local dest stamp owner
    load_pin "$1"
    dest="$root/$targets"
    stamp="$cache/vendor/$digest"
    owner="$state/vendor/$name.sha256"
    case "$method" in
        vendor-file)
            if [ -f "$dest" ] && printf '%s  %s\n' "$digest" "$dest" | sha256sum --check --status; then return; fi
            require_owned_file "$dest" "$owner"
            fetch_pin
            install -D -m 644 "$archive" "$dest"
            record_owned_file "$dest" "$owner"
            ;;
        vendor-antigen)
            if [ -e "$dest/.git" ]; then
                check_vendor_revision "$dest"
                return
            fi
            fetch_pin
            if tar -xOf "$archive" --wildcards '*/bin/antigen.zsh' | cmp -s - "$dest/antigen.zsh"; then return; fi
            require_owned_file "$dest/antigen.zsh" "$owner"
            mkdir -p "$dest"
            tar -xf "$archive" --no-same-owner --strip-components=2 --wildcards -C "$dest" '*/bin/antigen.zsh'
            record_owned_file "$dest/antigen.zsh" "$owner"
            ;;
        vendor-tree)
            if [ -d "$dest" ] && [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$dest" ]; then return; fi
            if [ -e "$dest/.git" ]; then
                check_vendor_revision "$dest"
                return
            fi
            fetch_pin
            mkdir -p "$dest"
            tar -xf "$archive" --no-same-owner --strip-components=1 -C "$dest"
            mkdir -p "${stamp%/*}"
            printf '%s\n' "$dest" > "$stamp"
            ;;
        *) return 1 ;;
    esac
}

check_vendor_revision() {
    # Keep an existing checkout in place. Refuse to unpack over it.
    if [ "$(git -C "$1" rev-parse HEAD)" != "$version" ]; then
        printf '%s has a different revision: %s\n' "$name" "$1" >&2
        return 1
    fi
}

check_test_machine_pins() {
    awk -F '\t' '
        BEGIN {
            count = split("go node bun ruff restic br br-legacy uv biome bd dolt duckdb agentgateway pinki gitleaks", names, " ")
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
    root=$(cd "$(dirname "$0")/.." && pwd -P)
    if [ "${1:-}" = --check-test-machines ]; then
        [ "$#" -eq 2 ]
        check_test_machine_pins "$2"
        exit
    fi
    cache="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/ubuntu-setup"
    state="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/ubuntu-setup"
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
