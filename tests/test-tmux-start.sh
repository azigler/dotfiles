#!/usr/bin/env bash
set -eu

start=$(cd "${0%/*}/../tmux" && pwd)/start.sh
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/bin" "$work/home"
export PATH="$work/bin:$PATH" HOME="$work/home" TMUX_HOME_SESSION=zig-computer
export TMUX_START_BIN="$work/bin/tmux"
export TMUX_TEST_LOG="$work/calls" TMUX_TEST_READY="$work/ready" TMUX_TEST_START="$start"
unset TMUX OVERRIDE_TMUX __CFBundleIdentifier BASH_ENV ENV

cat > "$work/bin/tmux" <<'STUB'
#!/usr/bin/env bash
printf 'tmux %s\n' "$*" >> "$TMUX_TEST_LOG"
case $1 in
    list-sessions|has-session)
        if [[ $TMUX_TEST_CASE == hanging ]]; then exec sleep 20; fi
        if [[ ! -f $TMUX_TEST_READY ]]; then
            printf 'no server running on private socket\n' >&2
            exit 1
        fi
        [[ $1 != has-session || $TMUX_TEST_CASE != other || -f $TMUX_TEST_READY.own ]] || exit 1
        ;;
    new-session)
        if [[ $TMUX_TEST_CASE == hanging ]]; then exec sleep 20; fi
        touch "$TMUX_TEST_READY" "$TMUX_TEST_READY.own" ;;
    attach) [[ -f $TMUX_TEST_READY ]] ;;
    *) exit 42 ;;
esac
STUB
cat > "$work/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$TMUX_TEST_LOG"
case $* in
    *is-active*)
        case $TMUX_TEST_CASE in
            silent) exec sleep 20 ;;
            active) echo active ;;
            *) echo inactive ;;
        esac ;;
    *start*)
        case $TMUX_TEST_CASE in wait) exit 0 ;; silent) exec sleep 20 ;; esac
        touch "$TMUX_TEST_READY" ;;
    *) exit 42 ;;
esac
STUB
cat > "$work/bin/systemd-run" <<'STUB'
#!/usr/bin/env bash
printf 'systemd-run %s\n' "$*" >> "$TMUX_TEST_LOG"
touch "$TMUX_TEST_READY"
STUB
chmod +x "$work/bin/"*

# Private socket root as a second safety boundary behind the PATH stubs.
export TMUX_TMPDIR="$work/private"
mkdir -m 700 "$TMUX_TMPDIR"

pass=0 fail=0
run_case() {
    local shell=$1 expected=$2 status=0 calls
    export TMUX_TEST_CASE=$3
    : > "$TMUX_TEST_LOG"
    rm -f "$TMUX_TEST_READY" "$TMUX_TEST_READY.own"
    case $TMUX_TEST_CASE in
        up|other) touch "$TMUX_TEST_READY" ;;
        inside) export TMUX=private ;;
        otherhost) export TMUX_HOME_SESSION=elsewhere ;;
    esac
    if [[ $TMUX_TEST_CASE == nonterminal ]]; then
        timeout 2s "$shell" -fic 'source "$TMUX_TEST_START"; echo RETURNED' </dev/null >"$work/out" 2>&1 || status=$?
    else
        SHELL=/bin/sh timeout 12s script -eqc "${shell} -fic 'source \"\$TMUX_TEST_START\"; echo RETURNED'" /dev/null </dev/null >"$work/out" 2>&1 || status=$?
    fi
    unset TMUX
    export TMUX_HOME_SESSION=zig-computer
    calls=$(<"$TMUX_TEST_LOG")
    # All expected calls are ordered. No extra manager or tmux invocation can pass.
    local output
    output=$(<"$work/out")
    if [[ $status == 0 && $output == *RETURNED* && $output != *'no server running'* && $calls =~ $expected ]]; then
        printf 'PASS %s %s\n' "$shell" "$TMUX_TEST_CASE"
        pass=$((pass + 1))
    else
        printf 'FAIL %s %s (rc=%s)\n%s\n%s\n' "$shell" "$TMUX_TEST_CASE" "$status" "$calls" "$(<"$work/out")"
        fail=$((fail + 1))
    fi
}
nl=$'\n'
has='tmux has-session -t =zig-computer'
list='tmux list-sessions'
attach='tmux attach -t =zig-computer'
create='tmux new-session -d -s zig-computer'
state='systemctl --user is-active tmux\.service'
start_unit='systemctl --user start tmux\.service'
transient='systemd-run --user --quiet --collect -p Type=oneshot -p RemainAfterExit=yes /usr/bin/tmux new-session -d -s zig-computer'
for shell in bash zsh; do
    run_case "$shell" "^$has$nl$attach$" up
    run_case "$shell" "^$has$nl$list$nl$has$nl$create$nl$attach$" other      # a server without this session
    run_case "$shell" "^$has$nl$list$nl$state$nl$start_unit$nl$has$nl$attach$" inactive
    run_case "$shell" "^$has$nl$list$nl$state$nl$transient$nl$has$nl$attach$" active
    run_case "$shell" "^$has$nl$list$nl$state$nl$start_unit$nl$has$nl$create$nl$attach$" silent
    run_case "$shell" "^$has$nl$list$nl$state$nl$start_unit$nl$has$nl$create$nl$attach$" wait
    run_case "$shell" "^$has$" hanging      # it says so and returns; no attach that would hang
    run_case "$shell" "^${has%=*}=elsewhere$nl${has%=*}=elsewhere$nl${create%zig*}elsewhere$nl${attach%=*}=elsewhere$" otherhost
    run_case "$shell" '^$' nonterminal
    run_case "$shell" '^$' inside
done
printf '%s passed, %s failed\n' "$pass" "$fail"
[[ $fail == 0 ]]
