# Brew aliases
if [[ "$OSTYPE" == "darwin"* ]]; then
	alias abrew="/opt/homebrew/bin/brew"
	alias ibrew="arch -x86_64 /usr/local/bin/brew"
fi

# For .profile prompt
alias cpu="grep 'cpu ' /proc/stat | awk '{usage=(\$2+\$4)*100/(\$2+\$4+\$5)} END {print usage}' | awk '{printf(\"%.1f\n\", \$1)}'"
alias da="date '+%a %b %d 󰃭 %T %p'"

# Information aliases
alias topcpu="/bin/ps -eo pcpu,pid,user,args | sort -k 1 -r | head -10"
alias folders="du -h --max-depth=1"
alias mountedinfo="df -hT"
alias checkcommand="type -t"
alias openports='ss -nape --inet'
# tty-guarded: sudo/prompt aliases hang (not error) when run non-interactively
# (e.g. the harness's Bash tool) — see dotfiles-effn #3. Only defined in a real
# interactive, tty-attached shell, so Zig's habits are unaffected and a
# non-interactive caller falls through to the real, non-prompting command.
[[ -o interactive && -t 0 ]] && alias logs="sudo find /var/log -type f -exec file {} \; | grep 'text' | cut -d' ' -f1 | sed -e's/:$//g' | grep -v '[0-9]$' | xargs tail -f"
alias countfiles="for t in files links directories; do echo \`find . -type \${t:0:1} | wc -l\` \$t; done 2> /dev/null"

# Navigation aliases
# bd is beads (~/.local/bin/bd); the old bd='cd "$OLDPWD"' alias hid it (dotfiles-nllm6). Use cd - instead.
alias rmd='/bin/rm  --recursive --force --verbose '
alias home='cd ~'
alias cd..='cd ..'
alias ..='cd ..'
alias ...='cd ../..'
alias ....='cd ../../..'
alias .....='cd ../../../..'

up ()
{
	local d=""
	limit=$1
	for ((i=1 ; i <= limit ; i++))
		do
			d=$d/..
		done
	d=$(echo $d | sed 's/^\///')
	if [ -z "$d" ]; then
		d=..
	fi
	cd $d
}

# ls command aliases
# Interactive tty only (dotfiles-bqz4 review): an agent shell snapshot copies
# every alias, and colour codes or -i prompts break piped output and no-tty copies.
[[ $- == *i* && -t 0 ]] && alias ls="ls -aFh --color=always"
alias la='ls -Alh' # show hidden files
alias lx='ls -lXBh' # sort by extension
alias lk='ls -lSrh' # sort by size
alias lc='ls -lcrh' # sort by change time
alias lu='ls -lurh' # sort by access time
alias lr='ls -lRh' # recursive ls
alias lt='ls -ltrh' # sort by date
alias lm='ls -alh |more' # pipe through 'more'
alias lw='ls -xAh' # wide listing format
alias ll='ls -Fls' # long listing format
alias labc='ls -lap' # alphabetical sort
alias lf="ls -l | egrep -v '^d'" # files only
alias ldir="ls -l | egrep '^d'" # directories only

# chmod command aliases
alias mx='chmod a+x'
alias 000='chmod -R 000'
alias 644='chmod -R 644'
alias 666='chmod -R 666'
alias 755='chmod -R 755'
alias 777='chmod -R 777'

# openssl command aliases
alias sha1='openssl sha1'
alias sha256='openssl sha256'

# Search aliases
alias h="history | grep "
alias p="ps aux | grep "
alias f="find . | grep "

ftext ()
{
	grep -iIHrn --color=always "$1" . | less -r
}

# Better defaults
alias dir="ls -C --escape"
alias vdir="ls -l --escape"
alias grep="grep --color=auto"
[[ $- == *i* && -t 0 ]] && alias cp='cp -i'
[[ $- == *i* && -t 0 ]] && alias mv='mv -i'
[[ -o interactive && -t 0 ]] && alias rm='rm -Iv'
alias mkdir='mkdir -p'
alias psf='ps auxf'
alias ping='ping -c 10'
alias less='less -R'
alias cls='clear'
[[ -o interactive && -t 0 ]] && alias apt-get='sudo apt-get'
alias multitail='multitail --no-repeat -c'
alias freshclam='sudo freshclam'
alias vi='vim'
[[ -o interactive && -t 0 ]] && alias svi='sudo vi'
alias vis='vim "+set si"'

cd ()
{
	if [ -n "$1" ]; then
		builtin cd "$@"
	else
		builtin cd ~
	fi
}

trim()
{
	local var=$@
	var="${var#"${var%%[![:space:]]*}"}"
	var="${var%"${var##*[![:space:]]}"}"
	echo -n "$var"
}

# Durable-session-identity wrapper (P1, explore-qmsy): defines a claude() function
# that stamps a per-session attribution header (X-Session-Identity: session:window) so
# the agentgateway can attribute each LLM call to the durable tmux window. Preserves
# --dangerously-skip-permissions, passes args through, fails open, SUBSCRIPTION-SAFE
# (custom header only, never a gateway credential). Falls back to the plain alias if
# the wrapper file is missing.
# The lib is part of the AGENT TIER, which is not in this repo — it resolves
# through ~/.agents (see ./bootstrap-agents.sh). A missing lib WARNS instead of
# silently degrading: the silent fall-through cost gateway attribution with no
# error at all (the t6to failure). A machine with no agent tier lands here on
# purpose and keeps a working `claude`.
_CIW="$HOME/.agents/agents/lib/claude-identity-wrapper.sh"
if [ -f "$_CIW" ]; then
  . "$_CIW"
else
  echo "⚠ claude-identity-wrapper.sh missing (no agent tier under ~/.agents) — plain alias fallback; gateway attribution (X-Session-Identity) is OFF for this shell." >&2
  alias claude='claude --dangerously-skip-permissions'
fi
unset _CIW

# seat/ctap launchers — Zig-invokable seat-on-tap launches (dotfiles-4k0wf,
# 2026-08-20). Sourced AFTER the wrapper: seat-launch drives the claude()
# FUNCTION and refuses the bare binary (the bmbr invisible-launch hazard).
# Same missing-tier posture as the wrapper block above: warn, don't silently
# degrade.
_SL="$HOME/.agents/agents/lib/seat-launch.sh"
if [ -f "$_SL" ]; then
  . "$_SL"
else
  echo "⚠ seat-launch.sh missing (no agent tier under ~/.agents) — seat/ctap launchers unavailable in this shell." >&2
fi
unset _SL
#alias copilot='bun run copilot'
#alias codex='bun run codex'
#alias gemini='bun run gemini'
alias cursor='agent'
# goose ALWAYS runs the untrusted local model, so it always runs jailed (low-model-trust
# confinement, explore-qe32). To run goose UNjailed, call the binary directly: ~/.local/bin/goose
if [ -x "$HOME/explore/tools/goose-jail/goose-jailed.sh" ]; then
  alias goose="$HOME/explore/tools/goose-jail/goose-jailed.sh"
fi
#alias vercel='bun run vercel'

if [ -f "$HOME/.secrets" ]; then
    source "$HOME/.secrets"
fi

# Machine-local server aliases (UNTRACKED, per-box: e.g. `zig-computer` ->
# ssh to the box). Guarded, so this is a no-op on any machine without the
# file — which is why it costs upstream nothing to keep.
#
# Contract: `bash/.servers.bash_aliases` is TRACKED in this repo since 2026-11-03
# (dotfiles-glhe, Zig: track it, read the address from ~/.secrets). It holds no
# address: it expands $ZIG_COMPUTER_IP, which ~/.secrets exports, so ~/.secrets
# must be sourced first (the block above). sync.sh still does not link it: on a
# box that wants server aliases, symlink $HOME/.servers.bash_aliases to it by
# hand. A box without the link just skips this block (dotfiles-np0b removed a
# dangling leftover symlink here that pointed at a target which had never
# actually been created on this machine).
#
# This line was DROPPED in the 723-commit fast-forward on 2026-08-01 (the
# local version of this file sourced it; origin's sourced ~/.secrets instead,
# and the migration between them was flagged and then never done). Losing it
# undefined `zig-computer`, so sketchybar's hook clicked open an Alacritty
# window that ran `zsh -lic zig-computer`, failed, and closed instantly. The
# breakage surfaced two layers away from the file that caused it.
if [ -f "$HOME/.servers.bash_aliases" ]; then
    source "$HOME/.servers.bash_aliases"
fi

# --- Tailscale tailnet SSH aliases (zig-zone) ---
# `tailscale ip -4 <host>` is a tailnet-internal lookup that bypasses DNS —
# works on macOS regardless of which Tailscale variant is installed (the
# headless brew formula can't do MagicDNS; this still works).
# Fallback to bare hostname if tailscale isn't installed or the lookup fails.
alias ssh-zig='ssh ubuntu@$(tailscale ip -4 zig-computer 2>/dev/null || echo zig-computer)'
alias ssh-pico='ssh pico@$(tailscale ip -4 pico 2>/dev/null || echo pico)'

# --- Claude Code LLM routing ---
# The cc-gw / cc-direct / cc-route toggle lived here until 2026-07-28. It wrote
# ANTHROPIC_BASE_URL into ~/.claude/settings.json, which is now the WRONG home:
# that file is fleet-wide, and the gateway is reachable from some machines and
# not others (the since-decommissioned marketing-vps could not reach pico's tailnet
# address at all, and every claude call there failed while the config looked fine).
#
# Routing is now per-host and ON by default where it works, via the .zshenv tier —
# and, since 2026-07-29, ALSO re-derived at launch by the claude() wrapper below.
# The .zshenv tier alone was a shell-START-time setting: the harness's durable tmux
# panes hold zsh processes older than the move, so they never sourced it and every
# claude launched from them bypassed the gateway. Pico's request log went blind on
# 2026-07-28 with nothing to alarm on it. The wrapper reads the same per-host file
# per invocation, which makes the setting shell-age-independent.
#     zsh/.zig-computer.zshenv   exports ANTHROPIC_BASE_URL
#     zsh/.metis.zshenv          exports ANTHROPIC_BASE_URL
# zsh/.zshenv sources ~/.${HOST%%.*}.zshenv; sync.sh links the matching one — there
# is no list of hosts anywhere, so adding a box is just adding its file.
# (A third file existed for marketing-vps until 2026-08-08. It is the shape a
# NON-tailnet box needs: a loopback base URL plus an ssh -L held open by a
# per-host timer, because such a box cannot dial pico directly. Recover it from
# git history rather than re-deriving it if that case comes back.)
#
# The two things the old toggle also carried, and where they went:
#   - ANTHROPIC_DEFAULT_OPUS_MODEL=claude-opus-5[1m] — still set fleet-wide in
#     claude/settings.json. Harmless on a host with no gateway, and load-bearing
#     on one with it (behind a custom base URL, CC will not auto-upgrade to 1M
#     and a RESUMED session comes back at 200k — dotfiles-w1r).
#   - cc-direct as an ESCAPE HATCH, for when the gateway's o11y body-size limit
#     503s a huge request (context compaction is the usual victim). Replacement,
#     in the shell you are about to launch from:
#         CC_NO_GATEWAY=1 claude
#     (`unset ANTHROPIC_BASE_URL && claude` was the form until 2026-07-29 and no
#     longer bypasses anything — the wrapper re-derives the value. CC_NO_GATEWAY is
#     checked first.) For a lasting bypass, comment out the export in the per-host
#     .zshenv.

# --- goose through the pico agentgateway (local model + omni MCP) ---
# Runs goose with its OpenAI provider pointed at the gateway's local-model route
# (:15003 -> pico ollama). The omni MCP endpoint (:15001) is wired in goose's
# ~/.config/goose/config.yaml. Scoped to the goose invocation only (doesn't touch
# global OPENAI_* for other tools). Pick the model with GOOSE_MODEL (qwen3-coder:30b
# does tool-calling well; small models fumble it). goose presents its virtual key
# (sk-goose, from ~/.secrets) as OPENAI_API_KEY so its LLM calls are attributed to
# "goose"; the omni MCP header (~/.config/goose/config.yaml) carries the same key for
# tool scoping. Usage: goose-gw run -t "..."
alias goose-gw='OPENAI_API_KEY="$GATEWAY_GOOSE_KEY" OPENAI_HOST=http://pico:15003 goose'

# --- harness verbs (dotfiles-xl91, Zig 2026-11-01 "Ship as proposed") ---
# Short forms for the heaviest verbs in shell history (bv 171, lazygit 64, br 24).
# An existing alias or command of the same name WINS: each is defined only when
# the name is free, so a host's own alias is never clobbered by this file.
_harness_alias() { alias "$1" >/dev/null 2>&1 || command -v "$1" >/dev/null 2>&1 || alias "$1=$2"; }
_harness_alias lg  'lazygit'
_harness_alias bvt 'bv --robot-triage'
_harness_alias brd 'br ready'
_harness_alias brv 'br show'
unset -f _harness_alias
# cc-route showed the Claude routing (gateway vs direct) without changing it,
# until the cc-gw/cc-direct/cc-route toggle was retired on 2026-07-28. Its
# successor is gateway-switch's read-only status verb, so the muscle memory
# keeps working and reads the real switch. ccr is the short form.
# READ-ONLY by construction: gateway-switch lets a later verb override an
# earlier one, so cc-route forwards only `status` and `--check-request` (this
# host's status, nothing else). Any other word, `--host` included, is refused
# rather than forwarded; use gateway-switch.sh itself for anything more.
cc-route() {
  local gs="$HOME/.agents/agents/scheduler/gateway-switch.sh" a
  for a in "$@"; do
    case "$a" in
      status|--check-request) ;;
      *) echo "cc-route: read-only; '$a' is not passed to gateway-switch (use gateway-switch.sh itself)" >&2; return 2 ;;
    esac
  done
  if [ -f "$gs" ]; then bash "$gs" status "$@"
  else echo "cc-route: gateway-switch.sh is not on this host ($gs)" >&2; return 1; fi
}
alias ccr='cc-route'
