#!/bin/bash
# A builder's interactive shell loads no key of ~/.secrets; every other shell still does (dotfiles-pgyq2d).
set -u
here=$(cd "$(dirname "$0")/.." && pwd) t=$(mktemp -d) || exit 2
trap 'rm -rf -- "$t"' EXIT
echo 'export MADE_UP_KEY=made-up-value' > "$t/.secrets"
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1: got '$2', want '$3'"; fi; }
for sh in bash zsh; do
  command -v "$sh" > /dev/null || { echo "could not run $sh"; fail=$((fail + 1)); continue; }
  run() { env -i HOME="$t" PATH="$PATH" "$@" "$sh" -c '. "$1" > /dev/null 2>&1; echo "${MADE_UP_KEY:-none}"' _ "$here/bash/.bash_aliases"; }
  check "$sh: a shell of a person has the key" "$(run A=1)" made-up-value
  check "$sh: a builder's shell has none" "$(run DRAIN_TAP_LEASE=x)" none
  check "$sh: an empty lease is no builder" "$(run DRAIN_TAP_LEASE=)" made-up-value
done
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
