#!/bin/sh
# dom0: build the network services from scratch, or bring them back in line,
# and make sys-fw the default path. Safe to run again.
# Usage: sudo sh /srv/salt/netsvc/deploy.sh
#
# It restarts sys-dns. sys-fw is restarted only if no other
# qube is using it; otherwise its rules are reloaded in place, and you should
# restart it later to pick up any template changes.
set -eu
cfg=/srv/salt/netsvc/config.jinja
tpl=$(sed -n "s/.*'template': '\([^']*\)'.*/\1/p" "$cfg")

failed=0
run() {
  echo "== qubesctl $*"
  out=$(qubesctl --show-output "$@" 2>&1) || true
  echo "$out" | grep -E 'Succeeded|Failed|ERROR' || true
  echo "$out" | grep -qE 'Failed: +[1-9]|ERROR' && failed=1 || true
}

run state.sls netsvc.create
run --skip-dom0 --targets="$tpl" state.sls netsvc.template
qvm-shutdown --wait "$tpl"
run state.sls netsvc.dom0
run --skip-dom0 --targets=sys-fw state.sls netsvc.sys-fw
run --skip-dom0 --targets=sys-dns state.sls netsvc.sys-dns
# Contained qubes may not use disposables (netsvc/disposables.sls).
run state.sls netsvc.disposables

# Restart so rc.local and template changes take effect.
qvm-shutdown --wait sys-dns 2>/dev/null || true
others=$(qvm-ls --running --raw-data --fields name,netvm |
  awk -F'|' '$2 == "sys-fw" && $1 != "sys-dns" { print $1 }')
if [ -z "$others" ]; then
  qvm-shutdown --wait sys-fw 2>/dev/null || true
else
  echo "== sys-fw is in use ($(echo $others)): reloading its rules in place"
  # netsvc-fw-load keeps the old rules if the new ones don't load; a sys-fw
  # started from a template without it gets the plain reload.
  qvm-run --pass-io --user=root sys-fw 'if [ -x /usr/libexec/netsvc-fw-load ]; then /usr/libexec/netsvc-fw-load; else nft -f /rw/config/sys-fw.nft && /usr/libexec/netsvc-fw-sync; fi' </dev/null
  echo "   restart sys-fw when convenient, to pick up template changes"
fi
qvm-start sys-dns

run state.sls netsvc.blocklists
run state.sls netsvc.switch
# The browser policy (salt/browser-policy) is separate: see the README.

echo "== netsvc-check"
netsvc-check || failed=1
[ $failed -eq 0 ] && echo "deploy: done" || { echo "deploy: something failed; see above"; exit 1; }
