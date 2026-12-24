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
    tmux_command="${TMUX_START_BIN:-/usr/bin/tmux}"   # the variable is a test seam
fi

# Inside tmux there is nothing to start or attach. Creating the home session from
# here made a stray detached session on any host whose name differs from its
# session (dotfiles-ntisvu, 12-13): every new shell in the real session made one.
[ -n "$TMUX" ] && return

# One tmux session per host, named for it; a machine-local zshenv can name it
# (TMUX_HOME_SESSION) when the host name is not the session name.
session_name="${TMUX_HOME_SESSION:-$(hostname -s)}"

if [[ "$OSTYPE" == "linux-gnu"* ]]; then
    # Each call has a limit: a server that hangs must not hang the login.
    timeout 5 $tmux_command has-session -t "=$session_name" 2> /dev/null   # allow-suppress: only its exit code counts
    case $? in
        0) ;;
        124) echo "tmux: the server gave no answer in 5 s, so this shell is not attached. Try again: tmux attach -t $session_name" >&2; return ;;
        *)
            # No server at all: the user manager starts it. A server that this login started
            # would live in the scope of this login and could end with it (dotfiles-szsq66).
            # The unit is oneshot and stays `active` when its server dies; then a start does
            # nothing, and the server gets a unit of its own.
            # The unit makes the session zig-computer, so a host with another name starts its own.
            if [[ "$session_name" == zig-computer ]] &&
               ! timeout 2 $tmux_command list-sessions > /dev/null 2>&1; then   # allow-suppress: only its exit code counts
                if [[ "$(timeout 2 systemctl --user is-active tmux.service)" == active ]]; then
                    timeout 5 systemd-run --user --quiet --collect -p Type=oneshot -p RemainAfterExit=yes \
                        /usr/bin/tmux new-session -d -s "$session_name"
                else
                    timeout 5 systemctl --user start tmux.service
                fi
            fi
            # The server is there without this session, or the manager could not help.
            timeout 2 $tmux_command has-session -t "=$session_name" 2> /dev/null ||   # allow-suppress: as above
                TMUX='' timeout 5 $tmux_command new-session -d -s "$session_name" ;;
    esac
    $tmux_command attach -t "=$session_name"
    return
fi

$tmux_command has-session -t="$session_name" 2> /dev/null

if [[ $? -ne 0 ]]; then
    TMUX='' $tmux_command new-session -d -s "$session_name"
fi

if [[ -z "$TMUX" ]]; then
    $tmux_command attach -t "$session_name"
fi
