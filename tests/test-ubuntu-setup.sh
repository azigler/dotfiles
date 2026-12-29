#!/usr/bin/env bash
# Run each case in a private HOME with a closed command path and fake sudo.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)

check() {
    local case_name=$1 arch=${2:-amd64} release=${3:-26.04}
    local work
    mkdir -p "$root/.backup"
    work=$(mktemp -d "$root/.backup/ubuntu-setup.XXXXXX")
    if fixture "$work" "$case_name" "$arch" "$release"; then
        printf 'PASS %s %s %s\n' "$case_name" "$arch" "$release"
    else
        printf 'FAIL %s %s %s (%s)\n' "$case_name" "$arch" "$release" "$work" >&2
        cat "$work/out" >&2
        return 1
    fi
}

expect() {
    "$@" || { printf 'Expected: %s\n' "$*" >&2; exit 1; }
}

fixture() (
    export FIXTURE=$1 CASE_NAME=$2 ARCH=$3 RELEASE=$4
    export HOME="$FIXTURE/home" USER=fixture XDG_CACHE_HOME="$FIXTURE/cache"
    local work=$FIXTURE codename
    export XDG_STATE_HOME="$work/local-state"
    unset SETUP_TEST_MACHINE
    case "$RELEASE" in
        24.04) codename=noble ;;
        25.10) codename=questing ;;
        *) codename=resolute ;;
    esac
    if [ "$CASE_NAME" = worktree ]; then
        expect git init -q --template= "$work/main"
        expect git -C "$work/main" worktree add -q --orphan -b fixture "$work/repo"
    else
        expect git init -q --template= "$work/repo"
    fi
    mkdir -p "$HOME" "$work/bin" "$work/repo/tools" "$work/repo/codex" \
        "$work/state" "$work/etc/apt/sources.list.d" "$work/assets" "$work/etc/systemd/system"
    printf 'ID=ubuntu\nVERSION_ID=%s\nVERSION_CODENAME=%s\n' "$RELEASE" "$codename" > "$work/etc/os-release"
    printf 'old\n' > "$work/state/hostname"
    if [ "$CASE_NAME" = hostname ]; then printf 'zig-computer\n' > "$work/state/hostname"; fi
    for tool in bash sh env awk bzip2 cat chmod cmp cut date dirname find flock git gpg grep gzip head install jq ln mkdir readlink realpath sed sha256sum sort stat tail tar touch tr unzip; do
        ln -s "$(command -v "$tool")" "$work/bin/$tool"
    done

    cat > "$work/bin/fake" <<'STUB'
#!/usr/bin/env bash
set -eu
tool=${0##*/}
state=$FIXTURE/state
printf '%s %s\n' "$tool" "$*" >> "$FIXTURE/trace"
case "$tool" in
    timeout)
        [ "$1" = 600 ]
        shift
        exec "$@"
        ;;
    cloud-init)
        [ "$*" = 'status --wait' ]
        touch "$state/cloud-ready"
        # A cloud image often ends "degraded": done, with status 2.
        exit 2
        ;;
    sleep) : ;;
    apt-cache) [ "$1" = policy ]; printf '  Candidate: fixture\n' ;;
    dpkg)
        if [ "$1" = --compare-versions ]; then exec /usr/bin/dpkg "$@"; fi
        [ "$*" = --print-architecture ]
        printf '%s\n' "$ARCH"
        ;;
    dpkg-query)
        pkg=${*: -1}
        [ -f "$state/pkg-$pkg" ]
        if [ "$2" = '-f=${Version}' ]; then printf '1.104.6'; else printf 'install ok installed'; fi
        ;;
    hostname) cat "$state/hostname" ;;
    id) printf 'fixture\n' ;;
    loginctl) cat "$state/linger" ;;
    timedatectl) cat "$state/timezone" ;;
    getent) cat "$state/passwd" ;;
    systemctl)
        if [ "$1" = show ]; then
            printf 'no\n'
        elif [ "${*: -1}" = user-manager-revive.timer ]; then
            [ "$(cat "$state/revive-$1")" = 1 ]
        else
            [ -f "$state/${*: -1}" ]
        fi
        ;;
    sudo)
        if [ "$1" != -n ]; then printf 'sudo fixture: missing -n\n' >&2; exit 94; fi
        shift
        case "$1" in
            true) ;;
            dpkg)
                [ "$*" = 'dpkg --configure -a --force-confold' ]
                [ "$(readlink /proc/$$/fd/0)" = /dev/null ]
                if [ -f "$state/unconfigured" ]; then
                    touch "$state/recovered"
                fi
                ;;
            apt-get)
                if [ "$CASE_NAME" = failure ]; then printf 'APT fixture failed\n' >&2; exit 42; fi
                if [ "$CASE_NAME" = apt-resume ] && [ -f "$state/unconfigured" ] && [ ! -f "$state/recovered" ]; then
                    printf 'APT fixture: dpkg was interrupted\n' >&2
                    exit 43
                fi
                if [ "$CASE_NAME" = boot ] || [ "$CASE_NAME" = clone ]; then
                    if [ ! -f "$state/cloud-ready" ]; then printf 'APT fixture: cloud-init still running\n' >&2; exit 44; fi
                    if [ ! -f "$state/update-lock" ]; then
                        touch "$state/update-lock"
                        printf 'APT fixture: update lock busy\n' >&2
                        exit 45
                    fi
                fi
                ;;
            env)
                if [ "$(readlink /proc/$$/fd/0)" != /dev/null ]; then
                    printf 'APT fixture: stdin must be /dev/null\n' >&2
                    exit 46
                fi
                if [[ " $* " != *' -o DPkg::Options::=--force-confold '* ]]; then
                    printf 'APT fixture: missing --force-confold\n' >&2
                    exit 47
                fi
                if [ "$CASE_NAME" = tailscale-resume ] && [[ ${*: -1} == */tailscale*.deb ]] &&
                    [ ! -f "$state/recovered" ]; then
                    if [ -f "$state/unconfigured" ]; then
                        printf 'APT fixture: dpkg was interrupted\n' >&2
                        exit 43
                    fi
                    touch "$state/unconfigured"
                    printf 'APT fixture: stopped midway through Tailscale install\n' >&2
                    exit 48
                fi
                if [ "$CASE_NAME" = apt-resume ] && [ ! -f "$state/unconfigured" ]; then
                    touch "$state/pkg-git" "$state/unconfigured"
                    printf 'APT fixture: stopped midway through install\n' >&2
                    exit 48
                fi
                while [ "$1" != -y ]; do shift; done
                shift
                for pkg in "$@"; do
                    case "$pkg" in
                        */tailscale*.deb) pkg=tailscale ;;
                        */*) exit 96 ;;
                    esac
                    touch "$state/pkg-${pkg%=*}"
                done
                ;;
            hostnamectl) printf '%s\n' "$3" > "$state/hostname" ;;
            timedatectl) printf '%s\n' "$3" > "$state/timezone" ;;
            loginctl) printf 'yes\n' > "$state/linger" ;;
            chsh) printf 'fixture:x:1000:1000::%s:/usr/bin/zsh\n' "$HOME" > "$state/passwd" ;;
            systemctl)
                if [ "${*: -1}" = user-manager-revive.timer ]; then
                    case "$2:$3" in
                        enable:--now) value=1 ;;
                        disable:--now) value=0 ;;
                        *) exit 95 ;;
                    esac
                    printf '%s\n' "$value" > "$state/revive-is-enabled"
                    printf '%s\n' "$value" > "$state/revive-is-active"
                else
                    touch "$state/${*: -1}"
                fi
                ;;
            install)
                if [ "${*: -1}" = "$FIXTURE/etc/estate-test-machine" ]; then
                    [ "$1 $2 $3 $4 $5 $6 $7" = 'install -o root -g root -m 644' ]
                    [ ! -e "$XDG_STATE_HOME/dotfiles/ubuntu-setup/started" ]
                    shift 5
                else
                    shift
                fi
                [[ ${*: -1} == "$FIXTURE/etc/"* || ${*: -1} == "$FIXTURE/libexec/"* ]]
                exec /usr/bin/install "$@"
                ;;
            tee|mkdir|ln)
                [[ ${*: -1} == "$FIXTURE/etc/"* || ${*: -1} == "$FIXTURE/libexec/"* ]]
                exec "/usr/bin/$1" "${@:2}"
                ;;
            *) exit 95 ;;
        esac
        ;;
    curl)
        while [ "$1" != -o ]; do shift; done
        if [ "$CASE_NAME" = checksum ] && [[ "$3" == */agentgateway-linux-* ]]; then
            printf 'tampered\n' > "$2"
        else
            key=$(printf '%s' "$3" | sha256sum | cut -d ' ' -f1)
            /usr/bin/cp "$FIXTURE/assets/$key" "$2"
        fi
        ;;
    sync.sh) exec bash "$FIXTURE/repo/sync-real.sh" "$@" ;;
    rustup-init)
        mkdir -p "$HOME/.cargo/bin"
        for exe in cargo rustup; do /usr/bin/cp "$FIXTURE/bin/fake" "$HOME/.cargo/bin/$exe"; done
        ;;
    rustup)
        if [ "$CASE_NAME" = rust ] && [ "$1" = run ] && [ ! -f "$state/rust-ready" ]; then exit 1; fi
        if [ "$1" = toolchain ]; then touch "$state/rust-ready"; fi
        printf 'rustc fixture\n'
        ;;
    cargo)
        while [ "$1" != --root ]; do shift; done
        install -D "$FIXTURE/bin/fake" "$2/bin/pinki"
        ;;
    npm)
        if [ "$*" = --version ]; then printf '11.0.0\n'; exit; fi
        [ "$1" = ci ] && [ "$2" = --prefix ]
        dest=$3
        for exe in gemini codex copilot vercel; do
            files=("$dest/vendor/$exe"*.tgz)
            [ -f "${files[0]}" ]
            install -D "$FIXTURE/bin/fake" "$dest/node_modules/.bin/$exe"
        done
        install -D "$FIXTURE/bin/fake" "$dest/node_modules/.bin/vc"
        ;;
    agentgateway|claude|uv|goose|gitleaks|gemini|codex|copilot|vercel)
        [ "$*" = --version ]
        if [[ "$0" == "$HOME/.bun/bin/"* ]]; then
            printf '%s 999.0.0\n' "$tool"
        else
            printf '%s 0.0.1\n' "$tool"
        fi
        ;;
    git)
        [ "$CASE_NAME" = clone ] && [ "$1" = clone ]
        mkdir dotfiles
        printf '%s\n' '#!/usr/bin/env bash' 'echo "clone fixture reached setup"' > dotfiles/ubuntu.setup.sh
        ;;
    br) printf 'br fixture\n' ;;
    br-router-install.sh)
        router="$HOME/.local/opt/br-router/fixture"
        mkdir -p "$router"
        /usr/bin/cp "${0%/*}"/br-router "${0%/*}"/br-router-bd.py "$router/"
        printf 'list=%s\n' "$2" > "$router/br-router.conf"
        ln -sfnT "$router/br-router" "$HOME/.local/bin/br"
        ;;
    *) exit 93 ;;
esac
STUB
    chmod +x "$work/bin/fake"
    for tool in apt-cache dpkg dpkg-query hostname id loginctl timedatectl getent systemctl sudo curl timeout sleep; do
        ln -s fake "$work/bin/$tool"
    done
    if [ "$CASE_NAME" = boot ] || [ "$CASE_NAME" = clone ]; then ln -s fake "$work/bin/cloud-init"; fi
    cp "$work/bin/fake" "$work/repo/sync.sh"
    printf 'UTC\n' > "$work/state/timezone"
    printf 'no\n' > "$work/state/linger"
    printf 'fixture:x:1000:1000::%s:/usr/bin/bash\n' "$HOME" > "$work/state/passwd"
    printf '0\n' > "$work/state/revive-is-enabled"
    printf '0\n' > "$work/state/revive-is-active"

    if [ "$CASE_NAME" != manual ]; then
        mkdir -p "$HOME/.agents/agents/"{bin,lib}
        cp "$work/bin/fake" "$HOME/.agents/agents/bin/br-router-install.sh"
        cat > "$HOME/.agents/agents/bin/br-router" <<'ROUTER'
#!/usr/bin/env bash
exec "$HOME"/.local/opt/br/*/br "$@"
ROUTER
        chmod +x "$HOME/.agents/agents/bin/br-router"
        touch "$HOME/.agents/agents/bin/br-router-bd.py" "$HOME/.agents/agents/lib/beads-migrated.tsv"
    fi

    # Redirect system paths in the copied script. All commands that would
    # change system state hit stubs, and all downloads are local fixture bytes.
    sed "s|/etc/|$work/etc/|g; s|/usr/local/libexec/|$work/libexec/|g" \
        "$root/ubuntu.setup.sh" > "$work/repo/ubuntu.setup.sh"
    sed -e "s|/etc/codex|$work/etc/codex|g" \
        "$root/sync.sh" > "$work/repo/sync-real.sh"
    (
        cd "$root"
        git ls-files -z -- bash biome bun cargo codex copilot cursor direnv editorconfig gemini gh git \
            ranger ripgrep ruff ssh tmux uv vim zsh |
            xargs -0 cp --parents -t "$work/repo"
    )
    cp "$root/download.sh" "$work/repo/"
    cp "$root/tools/ubuntu-setup-tools.sh" "$root/tools/ubuntu-setup-npm-lock.json" "$work/repo/tools/"
    python3 - "$root/ubuntu.setup.tsv" "$work" <<'PY'
import bz2
import hashlib
import io
import pathlib
import sys
import tarfile
import zipfile

pins, work = map(pathlib.Path, sys.argv[1:])
fake = (work / "bin/fake").read_bytes()
with (work / "repo/ubuntu.setup.tsv").open("w") as result:
    for line in pins.read_text().splitlines():
        if line.startswith("#"):
            continue
        fields = line.split("\t")
        name, _, method, targets = fields[:4]
        for column in (4, 6):
            url = fields[column]
            if url == "-":
                continue
            payload = fake + b"\n# " + url.encode() + b"\n"
            content = payload
            if method in ("tar", "tree", "cargo", "vendor-tree", "vendor-antigen", "zip", "wheel"):
                entries = targets.split()
                if method == "cargo":
                    entries = ["Cargo.toml"]
                elif method == "vendor-tree":
                    entries = [{"ohmyzsh": "oh-my-zsh.sh", "tpm": "tpm"}.get(name, name)]
                elif method == "vendor-antigen":
                    entries = ["bin/antigen.zsh"]
                out = io.BytesIO()
                if method in ("zip", "wheel"):
                    with zipfile.ZipFile(out, "w") as archive:
                        for entry in entries:
                            archive.writestr("fixture/" + entry, payload)
                else:
                    with tarfile.open(fileobj=out, mode="w:gz") as archive:
                        for entry in entries:
                            info = tarfile.TarInfo("fixture/" + entry)
                            info.mode = 0o755
                            info.size = len(payload)
                            archive.addfile(info, io.BytesIO(payload))
                content = out.getvalue()
            elif method == "bz2":
                content = bz2.compress(payload)
            # Different archives for the two architectures prevent a wrong URL
            # or digest from silently passing even with identical fake binaries.
            dest = work / "assets" / hashlib.sha256(url.encode()).hexdigest()
            dest.write_bytes(content)
            fields[column + 1] = hashlib.sha256(content).hexdigest()
        print(*fields, sep="\t", file=result)
PY

    local marker="$XDG_STATE_HOME/dotfiles/ubuntu-setup/started"
    local test_file="$work/etc/estate-test-machine" test_name=fixture-28
    case "$CASE_NAME" in
        regular|tailscale-list|vim-plug|antigen|newer|test-real)
            mkdir -p "${marker%/*}"
            touch "$marker"
            ;;
    esac
    case "$CASE_NAME" in
        test-marked|test-enabled|test-active|test-different)
            if [ "$CASE_NAME" = test-active ]; then test_name=x; fi
            printf '%s\n' "$test_name" > "$test_file"
            ;;
        test-bad-file) printf '%s\n\n' "$test_name" > "$test_file" ;;
        test-nul-file) printf '%s\0\n' "$test_name" > "$test_file" ;;
    esac
    case "$CASE_NAME" in
        test-enabled) printf '1\n' > "$work/state/revive-is-enabled" ;;
        test-active)
            printf '1\n' > "$work/state/revive-is-active"
            export SETUP_TEST_MACHINE=$test_name
            ;;
        test-create|test-real) export SETUP_TEST_MACHINE=$test_name ;;
        test-different) export SETUP_TEST_MACHINE=other-fixture ;;
        test-empty) export SETUP_TEST_MACHINE= ;;
        test-label) export SETUP_TEST_MACHINE=fixture.example ;;
        test-dash) export SETUP_TEST_MACHINE=-fixture ;;
        test-reserved) export SETUP_TEST_MACHINE=ZiG-CoMpUtEr ;;
        test-long) export SETUP_TEST_MACHINE=0123456789012345678901234567890123456789012345678901234567890123 ;;
    esac
    case "$CASE_NAME" in
        live|regular|newer)
            mkdir -p "$HOME/.local/bin"
            if [ "$CASE_NAME" = newer ]; then
                for tool in agentgateway claude uv goose gitleaks; do
                    printf '#!/bin/sh\nprintf "%%s 999.0.0\\n" "%s"\n' "$tool" > "$HOME/.local/bin/$tool"
                    chmod +x "$HOME/.local/bin/$tool"
                done
                mkdir -p "$HOME/.bun/bin"
                for tool in gemini codex copilot vercel; do
                    cp "$work/bin/fake" "$HOME/.bun/bin/$tool"
                done
                mkdir -p "$HOME/old"
                cp "$work/bin/fake" "$HOME/old/codex"
                ln -s "$HOME/old/codex" "$HOME/.local/bin/codex"
            else
                printf '#!/bin/sh\necho 1.0.0\n' > "$HOME/.local/bin/agentgateway"
                chmod +x "$HOME/.local/bin/agentgateway"
            fi
            ;;
        tailscale-list)
            printf '# local source\n' > "$work/etc/apt/sources.list.d/tailscale.list"
            ;;
        vim-plug|antigen)
            if [ "$CASE_NAME" = vim-plug ]; then
                plugin="$work/repo/vim/autoload/plug.vim"
            else
                plugin="$work/repo/zsh/.antigen/antigen.zsh"
            fi
            mkdir -p "${plugin%/*}"
            printf 'local plugin\n' > "$plugin"
            ;;
        tier|test-marked|test-enabled|test-active|test-create)
            scheduler="$HOME/.agents/agents/scheduler"
            mkdir -p "$scheduler" "$work/etc/systemd/journald.conf.d"
            for file in 99-zig-caps.journald.conf user-manager-revive.sh user-manager-revive.service user-manager-revive.timer; do
                printf '%s fixture\n' "$file" > "$scheduler/$file"
            done
            cp "$scheduler/99-zig-caps.journald.conf" "$work/etc/systemd/journald.conf.d/99-zig-caps.conf"
            ;;
        clone)
            mkdir "$work/clone-bin"
            ln -s "$work/bin/fake" "$work/clone-bin/git"
            awk '/^<!-- ubuntu-server-bootstrap -->$/ { block = 1 }
                block && /^\x60\x60\x60bash$/ { code = 1; next }
                code && /^\x60\x60\x60$/ { exit }
                code { print }' "$root/README.md" > "$work/clone.sh"
            (cd "$work" && PATH="$work/clone-bin:$work/bin" bash ./clone.sh) > "$work/out" 2>&1
            expect grep -Fxq 'clone fixture reached setup' "$work/out"
            expect grep -Fxq 'timeout 600 cloud-init status --wait' "$work/trace"
            expect test "$(grep -c '^sudo -n apt-get .*DPkg::Lock::Timeout=600 .* update$' "$work/trace")" = 2
            expect grep -Eq '^sudo -n env .*apt-get .*DPkg::Lock::Timeout=600 .* install -y ' "$work/trace"
            # Pasted again after a lost connection, from another folder: it goes on, without a second clone.
            (cd "$work/repo" && PATH="$work/clone-bin:$work/bin" bash "$work/clone.sh") >> "$work/out" 2>&1 || true
            expect test "$(grep -Fxc 'clone fixture reached setup' "$work/out")" = 2
            expect test "$(grep -c '^git clone ' "$work/trace")" = 1
            exit ;;
    esac

    export PATH="$work/bin"
    if [ "$CASE_NAME" = no-sudo-n ]; then
        local sudo_status=0
        # shellcheck disable=SC2024 # This sudo is the fixture stub.
        sudo true > "$work/out" 2>&1 || sudo_status=$?
        expect test "$sudo_status" = 94
        expect grep -Fxq 'sudo fixture: missing -n' "$work/out"
        exit
    fi
    local status=0
    printf 'fixture stdin\n' > "$work/stdin"
    (
        if [ "$CASE_NAME" = test-create ]; then umask 077; fi
        cd "$work/repo" && bash ./ubuntu.setup.sh
    ) < "$work/stdin" > "$work/out" 2>&1 || status=$?
    case "$CASE_NAME" in
        test-different|test-real|test-empty|test-label|test-dash|test-reserved|test-long|test-bad-file|test-nul-file)
            case "$CASE_NAME" in
                test-different) expect grep -Fxq "SETUP_TEST_MACHINE differs from $test_file" "$work/out" ;;
                test-real) expect grep -Fxq 'Refusing to mark a machine with an existing setup start as a test machine' "$work/out" ;;
                test-bad-file|test-nul-file) expect grep -Fxq "Invalid test machine name in $test_file" "$work/out" ;;
                *) expect grep -Fxq 'Invalid SETUP_TEST_MACHINE name (use a hostname label other than zig-computer)' "$work/out" ;;
            esac
            expect test "$status" = 1
            expect test ! -e "$XDG_CACHE_HOME"
            expect test ! -e "$HOME/.local/bin"
            if [ "$CASE_NAME" = test-real ]; then
                expect test -f "$marker"
            else
                expect test ! -e "${marker%/*}"
            fi
            case "$CASE_NAME" in
                test-different) printf '%s\n' "$test_name" | expect cmp - "$test_file" ;;
                test-bad-file) printf '%s\n\n' "$test_name" | expect cmp - "$test_file" ;;
                test-nul-file) printf '%s\0\n' "$test_name" | expect cmp - "$test_file" ;;
                *) expect test ! -e "$test_file" ;;
            esac
            exit ;;
        live|worktree)
            expect test ! -e "$marker"
            expect test ! -e "$XDG_CACHE_HOME"
            if [ "$CASE_NAME" = live ]; then
                expect grep -Fq "already in use: $HOME/.local/bin/agentgateway" "$work/out"
                expect test ! -L "$HOME/.local/bin/agentgateway"
            else
                expect grep -Fq 'Use a full clone' "$work/out"
            fi
            expect test "$status" = 1
            exit ;;
        regular)
            expect test ! -L "$HOME/.local/bin/agentgateway"
            expect grep -Fq "Refusing to replace $HOME/.local/bin/agentgateway" "$work/out"
            expect test "$status" = 1
            exit ;;
        tailscale-list|vim-plug|antigen)
            if [ "$CASE_NAME" = tailscale-list ]; then
                expect grep -Fxq '# local source' "$work/etc/apt/sources.list.d/tailscale.list"
            else
                expect grep -Fxq 'local plugin' "$plugin"
            fi
            expect grep -Fq 'Refusing to replace ' "$work/out"
            expect test "$status" = 1
            exit ;;
        unsupported-release|unsupported-arch)
            expect test "$status" = 1
            expect test ! -e "$XDG_CACHE_HOME"
            if [ "$CASE_NAME" = unsupported-release ]; then
                expect grep -Fq 'Expected Ubuntu 25.10 or 26.04, got 24.04' "$work/out"
            else
                expect grep -Fq "Unsupported processor $ARCH" "$work/out"
            fi
            exit ;;
        apt-resume|tailscale-resume)
            expect test "$status" = 48
            expect grep -Fq 'stopped midway through' "$work/out"
            : > "$work/trace"
            if ! (cd "$work/repo" && bash ./ubuntu.setup.sh) < "$work/stdin" > "$work/resume" 2>&1; then
                cat "$work/resume" >&2
                exit 1
            fi
            expect test -f "$marker"
            expect test -f "$work/state/pkg-jq"
            expect grep -Fxq 'Setup ok' "$work/resume"
            expect awk '/^sudo -n dpkg --configure -a --force-confold$/ { repair=NR }
                /^sudo -n (apt-get |env .*apt-get )/ && !first_apt { first_apt=NR }
                END { exit !(repair && repair < first_apt) }' "$work/trace"
            exit ;;
        failure)
            [ "$status" = 42 ] &&
                grep -Fxq 'Setup missing: Ubuntu packages (exit 42)' "$work/out" &&
                [ "$(grep -c '^sudo -n apt-get .* update$' "$work/trace")" = 3 ] &&
                ! grep -Fq '==> host settings' "$work/out"
            exit ;;
        checksum)
            [ "$status" = 1 ] &&
                grep -Fq 'agentgateway SHA256 mismatch' "$work/out" &&
                grep -Fxq 'Setup missing: install agentgateway (exit 1)' "$work/out" &&
                [ ! -e "$HOME/.local/bin/agentgateway" ] &&
                ! grep -Fq '==> install agctl' "$work/out"
            exit ;;
    esac
    expect test "$status" = 0

    case "$CASE_NAME" in
        release)
            grep -Fq "Ubuntu $RELEASE, $ARCH" "$work/out" &&
                grep -Fq "agentgateway-linux-$ARCH" "$work/trace"
            ;;
        hostname)
            grep -Eq '^sudo -n apt-get .+ update$' "$work/trace" &&
                [ -f "$work/state/pkg-jq" ] &&
                ! grep -Fq 'hostnamectl set-hostname' "$work/trace"
            ;;
        cli)
            grep -Fq 'npm ci --prefix ' "$work/trace" || exit 1
            for cli in gemini codex copilot vercel; do
                [ -x "$HOME/.local/bin/$cli" ] || exit 1
            done
            ;;
        zsh)
            [ -f "$work/repo/zsh/.antigen/antigen.zsh" ] &&
                grep -Fq 'sync.sh zsh' "$work/trace" &&
                awk '/^==> vendor zsh$/ { vendor=NR } /^==> sync zsh$/ { sync=NR }
                    END { exit !(vendor && vendor < sync) }' "$work/out"
            ;;
        gateway)
            grep -Eq '/releases/download/v[0-9.]+/agentgateway-linux-' "$work/trace" &&
                grep -Eq '/releases/download/v[0-9.]+/agctl-linux-' "$work/trace"
            ;;
        packages)
            for pkg in jq bubblewrap nginx fail2ban tmux; do
                [ -f "$work/state/pkg-$pkg" ] || exit 1
            done
            for cli in bd dolt duckdb pinki br restic; do
                [ -x "$HOME/.local/bin/$cli" ] || exit 1
            done
            expect grep -Fxq America/Los_Angeles "$work/state/timezone"
            expect grep -Fxq yes "$work/state/linger"
            expect grep -q ':/usr/bin/zsh$' "$work/state/passwd"
            expect test -f "$work/state/tailscaled.service"
            ;;
        boot)
            expect grep -Fxq '  cloud-init ended with status 2, going on' "$work/out"
            expect grep -Fxq 'timeout 600 cloud-init status --wait' "$work/trace"
            expect test "$(grep -c '^sudo -n apt-get .*DPkg::Lock::Timeout=600 .* update$' "$work/trace")" = 2
            expect test "$(grep -c '^sudo -n env .*apt-get .*DPkg::Lock::Timeout=600 .* install -y ' "$work/trace")" = 2
            ;;
        tier|test-marked|test-enabled|test-active|test-create)
            expect cmp "$scheduler/user-manager-revive.sh" "$work/libexec/user-manager-revive"
            expect test -x "$work/libexec/user-manager-revive"
            for unit in user-manager-revive.service user-manager-revive.timer; do
                expect cmp "$scheduler/$unit" "$work/etc/systemd/system/$unit"
            done
            expect grep -Fxq 'sudo -n systemctl daemon-reload' "$work/trace"
            if [ "$CASE_NAME" != tier ]; then
                expect grep -Fxq "sudo -n hostnamectl set-hostname $test_name" "$work/trace"
                expect grep -Fxq "$test_name" "$work/state/hostname"
                local banner="Test machine: $test_name (setup keeps user-manager-revive.timer off)"
                expect test "$(head -n 1 "$work/out")" = "$banner"
                expect test "$(grep -Fxc "$banner" "$work/out")" = 1
                if grep -Fx 'sudo -n systemctl enable --now user-manager-revive.timer' "$work/trace"; then
                    printf 'Test setup enabled the revive timer\n' >&2
                    exit 1
                fi
                expect grep -Fxq 0 "$work/state/revive-is-enabled"
                expect grep -Fxq 0 "$work/state/revive-is-active"
                if [ "$CASE_NAME" = test-enabled ] || [ "$CASE_NAME" = test-active ]; then
                    expect grep -Fxq 'sudo -n systemctl disable --now user-manager-revive.timer' "$work/trace"
                fi
                if [ "$CASE_NAME" = test-create ]; then
                    printf '%s\n' "$test_name" | expect cmp - "$test_file"
                    expect test "$(stat -c %a "$test_file")" = 644
                    expect grep -Fxq "sudo -n install -o root -g root -m 644 /dev/stdin $test_file" "$work/trace"
                    unset SETUP_TEST_MACHINE
                    printf 'old\n' > "$work/state/hostname"
                    : > "$work/trace"
                    if ! (cd "$work/repo" && bash ./ubuntu.setup.sh) > "$work/again" 2>&1; then
                        cat "$work/again" >&2
                        exit 1
                    fi
                    expect test "$(head -n 1 "$work/again")" = "$banner"
                    expect grep -Fxq "sudo -n hostnamectl set-hostname $test_name" "$work/trace"
                    expect grep -Fxq 0 "$work/state/revive-is-enabled"
                    expect grep -Fxq 0 "$work/state/revive-is-active"
                    if grep -F " $test_file" "$work/trace"; then exit 1; fi
                fi
                exit
            fi
            expect test "$(head -n 1 "$work/out")" = '==> platform'
            expect grep -Fxq 'sudo -n hostnamectl set-hostname zig-computer' "$work/trace"
            expect test ! -e "$test_file"
            expect grep -Fxq 'sudo -n systemctl enable --now user-manager-revive.timer' "$work/trace"
            expect grep -Fxq 1 "$work/state/revive-is-enabled"
            expect grep -Fxq 1 "$work/state/revive-is-active"
            if grep -F 'sudo -n systemctl restart systemd-journald' "$work/trace"; then exit 1; fi
            printf 'changed journal fixture\n' > "$scheduler/99-zig-caps.journald.conf"
            (cd "$work/repo" && bash ./ubuntu.setup.sh) > "$work/again" 2>&1
            expect cmp "$scheduler/99-zig-caps.journald.conf" "$work/etc/systemd/journald.conf.d/99-zig-caps.conf"
            expect grep -Fxq 'sudo -n systemctl restart systemd-journald' "$work/trace"
            ;;
        newer)
            for tool in agentgateway claude uv goose gitleaks; do
                expect test ! -L "$HOME/.local/bin/$tool"
                expect test "$("$HOME/.local/bin/$tool" --version)" = "$tool 999.0.0"
                expect test "$(grep -Fc "Keeping $tool 999.0.0" "$work/out")" = 1
            done
            for tool in gemini codex copilot vercel; do
                expect test "$(readlink "$HOME/.local/bin/$tool")" = "$HOME/.bun/bin/$tool"
                expect test "$(grep -Fc "Keeping $tool 999.0.0" "$work/out")" = 1
            done
            expect test "$(readlink "$HOME/.local/bin/vc")" = "$HOME/.bun/bin/vercel"
            ;;
        curl-limits)
            expect grep -Eq '^curl .*--connect-timeout [0-9]+ .*--speed-time [0-9]+ .*--retry [0-9]+ ' "$work/trace"
            ;;
        rust)
            expect grep -Fq 'rustup toolchain install ' "$work/trace"
            expect grep -Fq -- '--no-self-update' "$work/trace"
            ;;
        nix)
            grep -Fq 'sync.sh zsh' "$work/trace" &&
                ! grep -Eq 'nixos.org/nix|sync.sh nix' "$work/trace"
            ;;
        again)
            grep -Fxq 'Setup ok' "$work/out" &&
                grep -Fq 'br-router-install.sh --list ' "$work/trace" || exit 1
            find "$HOME" "$work/repo" "$work/state" "$work/etc" "$XDG_CACHE_HOME" "$XDG_STATE_HOME" -printf '%p %T@ %s %l\n' | sort > "$work/before"
            : > "$work/trace"
            (cd "$work/repo" && bash ./ubuntu.setup.sh) > "$work/again" 2>&1 || { cat "$work/again"; exit 1; }
            find "$HOME" "$work/repo" "$work/state" "$work/etc" "$XDG_CACHE_HOME" "$XDG_STATE_HOME" -printf '%p %T@ %s %l\n' | sort > "$work/after"
            cmp "$work/before" "$work/after" &&
                grep -Fxq 'Setup ok' "$work/again" &&
                ! grep -Eq '^(curl |npm ci |cargo .* install |br-router-install.sh |sudo -n (env|apt-get|hostnamectl|timedatectl|loginctl|chsh|systemctl|mkdir|ln))' "$work/trace"
            ;;
        profile)
            # shellcheck disable=SC2016 # The child shell reads fixture HOME and PATH.
            [ -f "$HOME/.local/bin/env" ] &&
                env PATH="$work/bin" bash -c '. "$HOME/.local/bin/env"; [[ $PATH == "$HOME"/.local/bin:* ]]'
            ;;
        order)
            grep -E '^(==> (platform|Ubuntu packages|host settings|Tailscale package and service|vendor zsh|sync zsh|install agentgateway|install br|install npm tools from lock)|Manual steps in order)$' "$work/out" > "$work/order"
            cat > "$work/expected" <<'ORDER'
==> platform
==> Ubuntu packages
==> host settings
==> Tailscale package and service
==> vendor zsh
==> sync zsh
==> install agentgateway
==> install br
==> install npm tools from lock
Manual steps in order
ORDER
            cmp "$work/expected" "$work/order"
            ;;
        manual)
            awk 'BEGIN { count=0 }
                /^Manual steps in order$/ { active=1 }
                active && /^[0-9]+\./ { if ($1 != count ".") invalid=1; count++ }
                END { exit !(count == 10 && !invalid) }' "$work/out" &&
                [ "$status" = 0 ] && ! grep -q '^Setup' "$work/out" &&
                [ "$(tail -n 1 "$work/out")" = 'Base ok. Next: steps 1 and 2 above. Step 2 installs the rest.' ] &&
                grep -Fq 'bash ./bootstrap-agents.sh && bash ./ubuntu.setup.sh' "$work/out"
            ;;
        *) exit 2 ;;
    esac
)

if [ "$#" -gt 0 ]; then
    check "$@"
else
    check release amd64 25.10
    check release arm64 25.10
    check release amd64 26.04
    check release arm64 26.04
    check unsupported-release amd64 24.04
    check unsupported-arch riscv64
    for case_name in hostname cli zsh gateway packages nix again failure checksum profile order manual \
        live worktree regular tailscale-list vim-plug antigen tier newer apt-resume tailscale-resume boot clone no-sudo-n curl-limits rust \
        test-marked test-enabled test-active test-create test-different test-real test-empty test-label test-dash test-reserved test-long \
        test-bad-file test-nul-file; do
        check "$case_name"
    done
fi
