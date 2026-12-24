#!/bin/bash

if [[ "$__CFBundleIdentifier" = *"VSCode"* || "$OVERRIDE_TMUX" = "true" ]]; then
  return
fi

# Only autostart/attach from a REAL interactive terminal. Non-interactive,
# sandboxed, or dispatched shells (e.g. the MUD servitor loop spawning Claude
# Code sessions) must NEVER reach the new-session/attach below: without a
# controlling TTY the tmux client blocks in poll forever, orphans to systemd,
# and leaks ~5MB each. ~93 of these accumulated in one day and filled VPS RAM
# until the box locked up (2026-06-17). A login terminal is an interactive
# shell ($- contains 'i') with stdin+stdout on a tty; anything else bails.
case "$-" in *i*) ;; *) return ;; esac
{ [ -t 0 ] && [ -t 1 ]; } || return

TMUX_PLUGIN_MANAGER_PATH="$HOME/.tmux/plugins/"

if [[ "$OSTYPE" == "darwin"* ]]; then
    tmux_command="/opt/homebrew/opt/tmux/bin/tmux"
elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
    tmux_command=tmux
fi

# Inside tmux there is nothing to start or attach. Creating the home session from
# here made a stray detached session on any host whose name differs from its
# session (dotfiles-ntisvu, 12-13): every new shell in the real session made one.
[ -n "$TMUX" ] && return

# One tmux session per host, named for it; a machine-local zshenv can name it
# (TMUX_HOME_SESSION) when the host name is not the session name.
session_name="${TMUX_HOME_SESSION:-$(hostname -s)}"

if [[ "$OSTYPE" == linux-gnu* ]]; then
    # The probe replaces the old has-session client. The timed read is in
    # the login shell, so a healthy server needs no timeout or manager process.
    if [[ -n ${ZSH_VERSION:-} ]]; then zmodload zsh/system; fi
    tmux_login_probe() {
        local fd pid line parent probe_stat
        local result=1 deadline=$((SECONDS + 1))
        parent=${BASHPID:-${sysparams[pid]}}
        exec {fd}< <(
            printf '%s\n' "${BASHPID:-${sysparams[pid]}}"
            exec "$tmux_command" list-sessions -F 'tmux-session:#{session_name}' 2>&1
        )
        if IFS= read -r -t 0.75 pid <&"$fd"; then
            while IFS= read -r -t 0.75 line <&"$fd"; do
                case "$line" in
                    "tmux-session:$session_name") result=0; break ;;
                    tmux-session:*) result=2 ;;  # Another session answered.
                    'no server running on '*|'error connecting to '*' (No such file or directory)'|'no sessions') ;;
                    *) printf '%s\n' "$line" >&2 ;;
                esac
                (( SECONDS < deadline )) || break
            done
            # EOF and timeout share a return code in zsh. Only signal the
            # probe if it is still this shell's child and gave no answer.
            if [[ $result == 1 && $pid == [0-9]* && -r /proc/$pid/stat ]]; then
                probe_stat=$(</proc/"$pid"/stat)
                case "${probe_stat##*) }" in
                    ?\ "$parent"\ *) kill -KILL "$pid" ;;
                esac
            fi
        fi
        exec {fd}<&-
        return "$result"
    }

    tmux_login() {
        local probe_rc=0 unit_state try
        tmux_login_probe || probe_rc=$?
        if [[ $probe_rc == 1 ]]; then
            if unit_state=$(timeout -k 0.1s 0.75s systemctl --user show \
                    --property=ActiveState --value tmux.service); then
                case "$unit_state" in
                    active)
                        timeout -k 0.1s 0.75s systemd-run --user --quiet --collect \
                            -p Type=oneshot -p RemainAfterExit=yes /bin/sh -c \
                            '/usr/bin/tmux has-session -t =zig-computer || /usr/bin/tmux new-session -d -s zig-computer' || :
                        ;;
                    *)
                        timeout -k 0.1s 0.75s systemctl --user start --no-block tmux.service || :
                        ;;
                esac
                for try in 1 2 3; do
                    if tmux_login_probe; then probe_rc=0; break; fi
                    if [[ $try != 3 ]]; then sleep 0.65; fi
                done
            fi
        fi
        if [[ $probe_rc != 0 ]]; then
            TMUX='' timeout --foreground -k 0.1s 0.75s "$tmux_command" new-session -d -s "$session_name" || return 0
        fi
        "$tmux_command" attach -t "$session_name"
    }

    tmux_login || :
    unset -f tmux_login tmux_login_probe
    return
fi

$tmux_command has-session -t="$session_name" 2> /dev/null

if [[ $? -ne 0 ]]; then
    TMUX='' $tmux_command new-session -d -s "$session_name"
fi

if [[ -z "$TMUX" ]]; then
    $tmux_command attach -t "$session_name"
fi
