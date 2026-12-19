# qubes-sys-dns

Salt states for Qubes OS 4.3 that give every qube one resolver of your own
and let you hold chosen qubes to a list of names:

- **`sys-fw`**, a firewall qube that replaces `sys-firewall` as the default.
  It sends every qube's DNS to `sys-dns`, drops DNS (53, 853) to anywhere
  else, drops forwarded IPv6, and enforces containment.
- **`sys-dns`**, a side qube running unbound: its own recursion from the root
  servers (or DNS-over-TLS, or DNSCrypt), DNSSEC validation, no private
  addresses on public names, a rate limit per qube, blocklists, and a log of
  every lookup by qube name.
- **Containment**: a qube on the list may only use its names, and may only
  connect to addresses `sys-dns` returned to it for them.

The design, step by step and by hand, is in the accompanying post. These
states do the same, with the parts the post only describes (the
containment feed, `netsvc.Allow`, the map pusher, the blocklist checker).

## What it changes on your machine

- New: a template (`fedora-44-netsvc`, cloned from `fedora-44-minimal`),
  `sys-fw`, `sys-dns` (at 10.137.0.53, autostarted), and `netsvc-dvm`, a
  disposable template contained to `raw.githubusercontent.com` that fetches
  the blocklists.
- dom0: a service that pushes the IP → qube map to `sys-dns` and `sys-fw`;
  a timer that refreshes the blocklists every 8 hours; the qrexec policies
  `30-netsvc.policy` and `30-netsvc-disposables.policy`; the commands
  `netsvc-check`, `netsvc-selftest` and `netsvc-why`.
- `default_netvm` becomes `sys-fw`, so every qube that follows the default
  (and `default-dvm`, so your disposables) moves behind it. `sys-whonix`
  too, if you have it. `sys-firewall` stays, with autostart off.
- Contained qubes lose `default_dispvm` and may not open anything in
  another qube (see `salt/netsvc/disposables.sls` for why).

Not changed: updates and the clock. Templates still update through the proxy
in `sys-net`, and dom0 and the clock use `updatevm` and `clockvm` as before,
so their lookups use the LAN's resolver.

Names that exist only on your LAN (a printer, a NAS) stop resolving: add
them as `private_domains` in `salt/netsvc/sys-dns.sls` and a zone in
`sys-dns`. A captive portal may need the stock path for a moment (below).

## Before you install: choose

All in `salt/netsvc/`:

- `containment.jinja`: which qubes are contained, and their names. It ships
  with only `netsvc-dvm` and `contain-test` (a test qube). Add a qube
  **before** it starts behind `sys-fw`, or it runs open until you do.
- `sys-dns.sls`: `upstream` (`recursion`, `dot` or `dnscrypt`) and
  `private_domains`.
- `blocklists.jinja`: the lists (HaGeZi Multi PRO and HaGeZi's encrypted-DNS
  list) and names never blocked.
- `config.jinja`: template names, and `lock_offline` (also lock qubes with no
  network out of disposables; off by default).

## Install

dom0 has no network, and everything here runs as root in dom0, so bring it
in through a qube and look at it before you unpack it.

In a qube (a disposable is fine):

```sh
git clone <this repository> qubes-sys-dns
```

Read it. Then, in dom0 (replace `<qube>`):

```sh
qvm-run -p <qube> 'tar -C qubes-sys-dns -cf - salt' > /tmp/qubes-sys-dns.tar
tar -tvf /tmp/qubes-sys-dns.tar        # only salt/netsvc/... and salt/browser-policy/...; no links
ls /srv/salt/netsvc /srv/salt/browser-policy 2>/dev/null   # nothing: don't overwrite something else
sudo tar -C /srv --no-same-owner -xf /tmp/qubes-sys-dns.tar
```

Edit the files under `/srv/salt/netsvc/` as you chose above, then:

```sh
sudo sh /srv/salt/netsvc/deploy.sh
```

It creates the qubes, sets up the template, dom0, `sys-fw` and `sys-dns`,
locks the contained qubes, restarts `sys-dns` (and `sys-fw`, if nothing else
is using it), fetches the blocklists, switches the default, and ends with
`netsvc-check`. It's safe to run again after any change.

### The browser policy (optional)

`salt/browser-policy` locks Firefox, Brave, Chrome and Chromium to the
system resolver (no DNS-over-HTTPS), and turns off saved passwords and
autofill. Apply it per template, then shut the template down:

```sh
sudo qubesctl --skip-dom0 --targets=<template> state.sls browser-policy
```

## Checking it

```sh
netsvc-check                          # anything not going through sys-fw
sudo qubesctl state.sls netsvc.test   # creates contain-test, once
netsvc-selftest                       # end to end: --quick, or --full
netsvc-why <qube>                     # what a contained qube was refused
```

Logs in `sys-dns`: `/rw/dnslog/queries.log` (every lookup, by qube) and
`/rw/dnslog/containment.log` (every decision for a contained qube).

## The states

| State | Runs in | Does | Post |
|---|---|---|---|
| `netsvc.create` | dom0 | the template, `sys-fw`, `sys-dns`, `netsvc-dvm` | steps 1–2 |
| `netsvc.template` | the template | packages, unbound's config, the scripts, the early fail-closed loader for `sys-fw`'s rules | steps 1, 4, 8 |
| `netsvc.dom0` | dom0 | the map service and pusher, the blocklist timer, the policy, the checks | steps 6–8 |
| `netsvc.sys-fw` | `sys-fw` | the rules, the containment list, `rc.local` | steps 4, 8 |
| `netsvc.sys-dns` | `sys-dns` | upstream, containment module, blocklist zones, `rc.local`, the feed and logger | steps 3, 6–8 |
| `netsvc.disposables` | dom0 | no disposables for contained qubes | step 8 |
| `netsvc.blocklists` | dom0 | fetch and install the lists now | step 7 |
| `netsvc.switch` | dom0 | `default_netvm` → `sys-fw` | step 5 |
| `netsvc.revert` | dom0 | back to `sys-firewall` | step 5 |
| `netsvc.test` | dom0 | `contain-test` | |

## Going back

```sh
sudo qubesctl state.sls netsvc.revert
```

`default_netvm`, `sys-whonix` and `default-dvm` go back to `sys-firewall`;
qubes you moved to `sys-fw` by hand are listed with the command to move
each. Everything else stays installed, so `netsvc.switch` puts it back. To
remove it all, revert, then `qvm-remove` `netsvc-dvm`, `sys-dns`, `sys-fw`
and the template, and delete the files `netsvc.dom0` and
`netsvc.disposables` put in dom0 (each is marked "Managed by Salt").

## Limits

- `sys-dns` is a single point of failure: when it's down, lookups fail.
- An allowed name opens an address, not a name: other sites on a shared
  address are reachable for the pair's lifetime (15 minutes to a day).
- Open qubes can still connect to any address they know.
- A contained qube's first connection to a new address is about a second
  late.
- IPv4 only; forwarded IPv6 is dropped.

## Licence

MIT; see `LICENSE`.
