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

fixture() (
    export FIXTURE=$1 CASE_NAME=$2 ARCH=$3 RELEASE=$4
    export HOME="$FIXTURE/home" USER=fixture XDG_CACHE_HOME="$FIXTURE/cache"
    local work=$FIXTURE codename
    if [ "$RELEASE" = 25.10 ]; then codename=questing; else codename=resolute; fi
    mkdir -p "$HOME" "$work/bin" "$work/repo/tools" "$work/repo/codex" \
        "$work/state" "$work/etc/apt/sources.list.d" "$work/assets"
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
    apt-cache) [ "$1" = policy ]; printf '  Candidate: fixture\n' ;;
    dpkg) [ "$*" = --print-architecture ]; printf '%s\n' "$ARCH" ;;
    dpkg-query)
        pkg=${*: -1}
        [ -f "$state/pkg-$pkg" ] && printf 'install ok installed'
        ;;
    hostname) cat "$state/hostname" ;;
    id) printf 'fixture\n' ;;
    loginctl) cat "$state/linger" ;;
    timedatectl) cat "$state/timezone" ;;
    getent) cat "$state/passwd" ;;
    systemctl) [ -f "$state/${*: -1}" ] ;;
    sudo)
        if [ "$1" = -n ]; then shift; fi
        case "$1" in
            true) ;;
            apt-get)
                if [ "$CASE_NAME" = failure ]; then printf 'APT fixture failed\n' >&2; exit 42; fi
                ;;
            env)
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
            systemctl) touch "$state/${*: -1}" ;;
            install|tee|mkdir|ln)
                [[ ${*: -1} == "$FIXTURE/etc/"* ]]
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
    rustup) printf 'rustc fixture\n' ;;
    cargo)
        while [ "$1" != --root ]; do shift; done
        install -D "$FIXTURE/bin/fake" "$2/bin/pinki"
        ;;
    npm)
        [ "$1" = ci ] && [ "$2" = --prefix ]
        dest=$3
        for exe in gemini codex copilot vercel; do
            files=("$dest/vendor/$exe"*.tgz)
            [ -f "${files[0]}" ]
            install -D "$FIXTURE/bin/fake" "$dest/node_modules/.bin/$exe"
        done
        install -D "$FIXTURE/bin/fake" "$dest/node_modules/.bin/vc"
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
    for tool in apt-cache dpkg dpkg-query hostname id loginctl timedatectl getent systemctl sudo curl; do
        ln -s fake "$work/bin/$tool"
    done
    cp "$work/bin/fake" "$work/repo/sync.sh"
    printf 'UTC\n' > "$work/state/timezone"
    printf 'no\n' > "$work/state/linger"
    printf 'fixture:x:1000:1000::%s:/usr/bin/bash\n' "$HOME" > "$work/state/passwd"

    if [ "$CASE_NAME" = again ]; then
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

    export PATH="$work/bin"
    local status=0
    (cd "$work/repo" && bash ./ubuntu.setup.sh) > "$work/out" 2>&1 || status=$?
    case "$CASE_NAME" in
        failure)
            [ "$status" = 42 ] &&
                grep -Fxq 'Setup missing: Ubuntu packages (exit 42)' "$work/out" &&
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
    [ "$status" = 0 ] || exit "$status"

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
            for cli in bd dolt pinki br restic; do
                [ -x "$HOME/.local/bin/$cli" ] || exit 1
            done
            ;;
        nix)
            grep -Fq 'sync.sh zsh' "$work/trace" &&
                ! grep -Eq 'nixos.org/nix|sync.sh nix' "$work/trace"
            ;;
        again)
            grep -Fxq 'Setup ok' "$work/out" &&
                grep -Fq 'br-router-install.sh --list ' "$work/trace" || exit 1
            find "$HOME" "$work/repo" "$work/state" "$work/etc" "$XDG_CACHE_HOME" -printf '%p %T@ %s %l\n' | sort > "$work/before"
            : > "$work/trace"
            (cd "$work/repo" && bash ./ubuntu.setup.sh) > "$work/again" 2>&1 || { cat "$work/again"; exit 1; }
            find "$HOME" "$work/repo" "$work/state" "$work/etc" "$XDG_CACHE_HOME" -printf '%p %T@ %s %l\n' | sort > "$work/after"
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
                grep -Fxq 'Setup missing: br router (complete step 2)' "$work/out"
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
    for case_name in hostname cli zsh gateway packages nix again failure checksum profile order manual; do
        check "$case_name"
    done
fi
