# Your own DNS for Qubes OS: a resolver qube, and qubes that can only reach their own names

Qubes OS isolates almost everything. One exception: DNS. Out of the box, every qube
sends its lookups through `sys-firewall` and `sys-net` to whatever resolver
the network you're on hands out: the hotel's, the café's, your ISP's. The
lookups go in plain text, nobody checks DNSSEC, and nobody knows which qube
asked. And if you try to lock a qube down with `qvm-firewall` and a hostname
("this qube may reach only `api.example.com`"), you find the firewall looks
the name up once, when the rules load, while the qube looks it up again
later and may get a different address.

This post builds the alternative, step by step, from a stock Qubes 4.3
install:

1. **A firewall qube of our own, `sys-fw`**, that sends every qube's DNS to
   one resolver and drops DNS to anywhere else.
2. **A resolver qube, `sys-dns`**, running unbound: its own recursion from
   the root servers, DNSSEC validation, no private addresses on public
   names (no DNS rebinding), a rate limit per qube.
3. **A log of every lookup by qube name.**
4. **Blocklists**, fetched without giving the resolver internet access.
5. **Containment**: a qube that may reach only the names on its list. Its
   lookups for any other name are refused, and the firewall lets it connect
   only to addresses the resolver gave it for allowed names.

The first four are complete here, with every file. Containment is
explained in full, but its programs are a few hundred lines each, so for
those I point to the source rather than paste it.

You don't have to type any of it. Everything in this post is also a set of
Salt states, linked at the end, which build the same thing in one run.
Read the steps as a walkthrough of what those states do; follow them by
hand if you want to understand each piece, or try one at a time.

Everything below runs in **dom0** unless it says otherwise. It was built and
tested on Qubes 4.3 with Fedora 44 templates; adjust the template names to
yours.

## The shape of it

```
 internet
    |
 sys-net        the network cards, unchanged
    |
 sys-fw         our firewall: redirects DNS, drops other DNS, contains qubes
  |   \
  |    sys-dns  the resolver: a side qube, not in the traffic path
  |
 your qubes
```

Why two qubes, not one? Qubes' own advice is not to run DNS in the
firewall qube, and it's good advice: the resolver is the program that parses
hostile answers from the internet. If it's ever compromised, you want the
attacker in a side qube, not in the box that enforces your firewall.

Why is `sys-dns` drawn off to the side, and not between `sys-fw` and
`sys-net`? Because most of what follows (the log by qube, the rate limit per
qube, containment) needs `sys-dns` to know which qube sent each query. A
Qubes network qube masquerades what it sends upstream: everything leaving
`sys-fw` for `sys-net` carries `sys-fw`'s address, not the qube's. A
resolver upstream of `sys-fw` would see one sender for everything. So
`sys-dns` is a client of `sys-fw`, like your app qubes. When `sys-fw`
redirects a qube's query to it, it rewrites only the destination and passes
it from one of its clients to another, with no masquerading on the way. The
query reaches `sys-dns` with the qube's own address on it.

## Step 0: what stock Qubes does, and what we keep

Every qube is told its DNS servers are 10.139.1.1 and 10.139.1.2. These
addresses don't exist: each network qube rewrites (DNATs) them to its own
upstream, hop by hop, until `sys-net` sends them to the LAN's resolver. We
keep the virtual addresses, since every qube already uses them, and change
where `sys-fw` sends them.

One thing to know before you start: in `sys-net`, Qubes sends queries
straight to the servers systemd-resolved got from DHCP. They never pass
through resolved itself. So turning on DNSSEC or DNS-over-TLS in
`sys-net`'s resolved protects `sys-net`'s own lookups and nobody else's.
That's one reason to do this in a qube of its own.

## Step 1: a template for the network services

Clone the minimal template, and install what both qubes need:

```sh
qvm-clone fedora-44-minimal fedora-44-netsvc
qvm-run -p -u root fedora-44-netsvc \
  'dnf -y install qubes-core-agent-networking nftables unbound bind-utils gawk python3-unbound python3-dns' </dev/null
```

`python3-unbound` and `python3-dns` are only needed for containment (step
5); `bind-utils` gives you `dig` for testing.

Two services must stay off in the template. The generic `nftables` service
flushes the whole ruleset when it starts or stops, which would wipe our
rules. unbound is started by hand in `sys-dns` only:

```sh
qvm-run -p -u root fedora-44-netsvc \
  'systemctl disable --now nftables unbound' </dev/null
```

Now unbound's configuration. It lives in the template, so `sys-dns` gets it
from there; anything per-qube goes in `/rw/config/unbound.d/`, which the
last line includes. Write this as `/etc/unbound/unbound.conf` in the
template (for example `qvm-run -p -u root fedora-44-netsvc 'cat > /etc/unbound/unbound.conf' < unbound.conf`,
after copying the file to dom0 safely; or edit it in the template with
`qvm-run -u root fedora-44-netsvc xterm`):

```
server:
    # sys-dns's fixed address (step 2). Nothing else listens.
    interface: 10.137.0.53
    port: 53
    do-ip6: no
    access-control: 0.0.0.0/0 refuse
    access-control: 127.0.0.0/8 allow
    access-control: 10.137.0.0/16 allow
    access-control: 10.138.0.0/16 allow
    module-config: "respip validator iterator"

    # No DNS rebinding: an answer that puts a private address on a public
    # name is dropped. A name that really should resolve to a private
    # address goes in a private-domain: line (in /rw/config/unbound.d/).
    private-address: 0.0.0.0/8
    private-address: 127.0.0.0/8
    private-address: 10.0.0.0/8
    private-address: 172.16.0.0/12
    private-address: 192.168.0.0/16
    private-address: 169.254.0.0/16
    private-address: 100.64.0.0/10
    private-address: ::/128
    private-address: ::1/128
    private-address: ::ffff:0:0/96
    private-address: fc00::/7
    private-address: fe80::/10

    # One qube can't starve the others. The busiest qube we measured
    # needed about 260 queries a second.
    ip-ratelimit: 1000
    ip-ratelimit-factor: 0

    username: "unbound"
    directory: "/etc/unbound"
    chroot: ""
    auto-trust-anchor-file: "/var/lib/unbound/root.key"
    harden-glue: yes
    harden-dnssec-stripped: yes
    qname-minimisation: yes
    hide-identity: yes
    hide-version: yes

    use-syslog: yes
    log-queries: yes
    log-replies: yes
    log-tag-queryreply: yes
    log-servfail: yes
    val-log-level: 2

    # Tells Firefox not to switch to its own DNS-over-HTTPS.
    local-zone: "use-application-dns.net." always_nxdomain

remote-control:
    control-enable: yes
    control-interface: /run/unbound.ctl
    control-use-cert: no

include: "/rw/config/unbound.d/*.conf"
```

With no `forward-zone`, unbound recurses from the root servers itself:
no third-party resolver sees your lookups in one place. If you'd rather
forward over DNS-over-TLS (Quad9 here), put this in
`/rw/config/unbound.d/upstream.conf` in `sys-dns` later:

```
server:
    tls-cert-bundle: "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem"
forward-zone:
    name: "."
    forward-tls-upstream: yes
    forward-addr: 9.9.9.9@853#dns.quad9.net
    forward-addr: 149.112.112.112@853#dns.quad9.net
```

Either way, unbound validates DNSSEC itself.

Shut the template down so the qubes built on it see the changes:

```sh
qvm-shutdown --wait fedora-44-netsvc
```

## Step 2: the two qubes

`sys-fw` is a network qube that replaces `sys-firewall` as the default.
It keeps the normal Qubes networking (addresses, routing, anti-spoofing),
but the Qubes firewall service is off: `qvm-firewall` rules won't apply to
its clients. Our own rules take their place.

```sh
qvm-create --class AppVM --template fedora-44-netsvc --label green sys-fw
qvm-prefs sys-fw provides_network True
qvm-prefs sys-fw netvm sys-net
qvm-prefs sys-fw memory 500
qvm-service sys-fw qubes-firewall off
```

`sys-dns` sits behind `sys-fw` and gets a fixed address, so the firewall
rules can name it. Qubes gives a qube 10.137.0.*qid* by default, so first
check nothing already has .53:

```sh
qvm-ls --raw-data --fields name,ip | grep '|10.137.0.53$'    # should print nothing

qvm-create --class AppVM --template fedora-44-netsvc --label green sys-dns
qvm-prefs sys-dns netvm sys-fw
qvm-prefs sys-dns ip 10.137.0.53
qvm-prefs sys-dns memory 500
qvm-prefs sys-dns autostart True
```

Starting `sys-dns` at boot starts `sys-fw` and `sys-net` with it.

Neither qube ever shows a window or plays a sound, so you can also take
those away: `qvm-prefs <qube> audiovm ''` and `qvm-features <qube> gui 0`.

## Step 3: `sys-dns` answers

Client qubes drop incoming connections by default, and `sys-dns` is a
client qube, so it has to accept the queries `sys-fw` sends it. Put this
in `sys-dns`'s `/rw/config/rc.local` (and `chmod 755` it):

```sh
#!/bin/sh
# iifname, not iif: eth0 gets a new index when sys-fw restarts, and a rule
# by index would silently stop matching (all DNS would fail).
nft add rule ip qubes custom-input iifname eth0 meta l4proto { tcp, udp } th dport 53 accept
mkdir -p /run/netsvc /rw/config/unbound.d
# Something for unbound.conf's include to find.
[ -e /rw/config/unbound.d/local.conf ] || : > /rw/config/unbound.d/local.conf
systemctl --no-block start unbound
```

Start it and try a lookup from inside:

```sh
qvm-start sys-dns
qvm-run -p sys-dns 'dig @10.137.0.53 example.com +short' </dev/null
# dnssec-failed.org is a test domain with a deliberately broken signature:
qvm-run -p sys-dns 'dig @10.137.0.53 dnssec-failed.org | grep status' </dev/null   # SERVFAIL
```

## Step 4: `sys-fw` sends all DNS there, and nowhere else

Write the rules as `/rw/config/sys-fw.nft` in `sys-fw`:

```
#!/usr/sbin/nft -f
define sysdns = 10.137.0.53

table ip sysfw
delete table ip sysfw
table ip sysfw {
  # Before Qubes' own dnat-dns chain, so Qubes' redirect to the LAN's
  # resolver never sees the queries. iifgroup 2 is "from a client qube".
  chain dns-to-sysdns {
    type nat hook prerouting priority dstnat - 10; policy accept;
    iifgroup 2 ip saddr != $sysdns ip daddr { 10.139.1.1, 10.139.1.2 } meta l4proto { tcp, udp } th dport 53 dnat to $sysdns
  }

  # Drop plain DNS and DNS-over-TLS to anything but sys-dns. These drops
  # live in our own table, which Qubes never touches, and a drop in any
  # table is final, so a change to Qubes' rules can't undo them.
  chain forward {
    type filter hook forward priority filter - 10; policy accept;
    iifgroup 2 ip saddr != $sysdns ip daddr != $sysdns meta l4proto { tcp, udp } th dport { 53, 853 } counter drop
  }
}

# The rules above are IPv4 only. Qubes gives a qube no IPv6 unless you
# turn it on, but if you do, nothing above would apply. So forwarded IPv6
# from clients is dropped.
table ip6 sysfw
delete table ip6 sysfw
table ip6 sysfw {
  chain forward {
    type filter hook forward priority filter - 10; policy accept;
    iifgroup 2 counter drop
  }
}

# Qubes drops new traffic between client qubes. Let queries to sys-dns
# through; nothing else between clients.
flush chain ip qubes custom-forward
add rule ip qubes custom-forward iifgroup 2 oifgroup 2 ip daddr $sysdns meta l4proto { tcp, udp } th dport 53 accept
```

Load it at boot from `sys-fw`'s `/rw/config/rc.local` (`chmod 755`):

```sh
#!/bin/sh
nft -f /rw/config/sys-fw.nft
```

That's enough to try it. But `rc.local` runs late in boot, after a client
qube could already have sent traffic, and if the file has a typo, `sys-fw`
forwards everything with no rules at all. The next section fixes both.

### Load the rules before any client can send, and fail closed

In the **template**, add a loader, `/usr/libexec/netsvc-fw-load` (`chmod 755`).
It puts in a table that drops everything `sys-fw` would forward, loads the
rules, and only then removes that table. If the rules don't load, nothing
is forwarded until you fix them:

```sh
#!/bin/sh
set -u
rules=/rw/config/sys-fw.nft
nft -f - <<'NFT' || logger -t netsvc -p daemon.crit "couldn't load the failsafe table"
table inet netsvc-failsafe
delete table inet netsvc-failsafe
table inet netsvc-failsafe {
  chain forward {
    type filter hook forward priority filter - 20; policy drop;
    counter
  }
}
NFT
if ! nft -f "$rules"; then
  logger -t netsvc -p daemon.crit "$rules didn't load: sys-fw forwards nothing"
  exit 1
fi
nft delete table inet netsvc-failsafe
```

The failsafe only hooks forwarding: `sys-fw`'s own traffic and qrexec
(which isn't IP) keep working, so you can still get in and fix it.

And a unit to run it early, `/etc/systemd/system/netsvc-fw-rules.service`:

```ini
[Unit]
Description=Load sys-fw's firewall rules, failing closed
# Only in sys-fw: the template is shared with sys-dns.
ConditionPathExists=/rw/config/sys-fw.nft
DefaultDependencies=no
# Our file adds a rule to Qubes' table, so Qubes' rules come first...
Wants=qubes-iptables.service
After=qubes-iptables.service rw.mount local-fs.target systemd-journald.socket
# ...and ours before the vif backend (which lets a client send), Qubes'
# network setup, and qrexec (dom0 starts the clients once it is up).
Before=xendriverdomain.service qubes-network.service qubes-network-uplink.service
Before=qubes-qrexec-agent.service qubes-misc-post.service
Conflicts=shutdown.target
Before=shutdown.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/libexec/netsvc-fw-load

[Install]
WantedBy=multi-user.target
```

Enable it in the template (`systemctl enable netsvc-fw-rules.service`),
shut the template down, restart `sys-fw`, and change `sys-fw`'s `rc.local` to load the
rules only if they aren't already in:

```sh
#!/bin/sh
nft list table ip sysfw >/dev/null 2>&1 || /usr/libexec/netsvc-fw-load
```

To prove it fails closed, break the file on a test copy of `sys-fw` and
watch a client lose its network while the copy itself, and qrexec, still
work.

## Step 5: switch the default

Start `sys-dns` (and so `sys-fw`) first: Qubes won't point a running qube
at a network qube that isn't running.

```sh
qvm-start sys-dns
qubes-prefs default_netvm sys-fw
qvm-prefs sys-firewall autostart False
```

Every qube that follows the default moves to `sys-fw`, including
`default-dvm` and so your disposables. A qube whose netvm you set by hand
stays where it is; list them with
`qvm-ls --raw-data --fields name,netvm | grep -v '|sys-fw$'` and move the
ones you want. If you use Whonix, `qvm-prefs sys-whonix netvm sys-fw`:
Tor still resolves its own names, but its traffic now passes `sys-fw`.

`sys-firewall` stays installed. Going back is one line:
`qubes-prefs default_netvm sys-firewall` (start it first).

### Check it

From any qube behind `sys-fw` that has `dig`:

```sh
dig example.com +short                          # an answer: through sys-dns
dig @1.1.1.1 example.com +time=3 +tries=1       # times out: other resolvers are dropped
dig dnssec-failed.org | grep status             # SERVFAIL: DNSSEC is checked
dig localtest.me +short                         # nothing: it resolves to 127.0.0.1, so it is dropped
```

And in `sys-dns`, the queries arrive with each qube's own address:

```sh
qvm-run -p -u root sys-dns 'journalctl -u unbound -n 20 -o cat' </dev/null
```

Two things change for you now. Names that only exist on your LAN (a
printer, a NAS) no longer resolve, unless you add each as a
`private-domain:` and a zone in `sys-dns`. And a captive portal that relies
on the LAN's resolver may need you to switch back for a moment while you
sign in.

## Step 6: which qube asked

`sys-dns` sees addresses. Only dom0 knows which qube has which address, so
dom0 tells it. In dom0, a qrexec service, `/etc/qubes-rpc/dns.ClientMap`
(`chmod 755`), prints the map:

```sh
#!/bin/sh
# "ip name template" for every qube behind sys-fw. template is the
# disposable template for disposables, "-" otherwise.
qvm-ls --raw-data --fields ip,name,netvm,class,template </dev/null |
  awk -F'|' '$3 == "sys-fw" && $1 != "-" { print $1, $2, ($4 == "DispVM" ? $5 : "-") }'
```

and a policy, `/etc/qubes/policy.d/30-netsvc.policy`, lets `sys-dns` (and,
for step 8, `sys-fw`) ask for it, and nobody else:

```
dns.ClientMap * sys-dns @adminvm allow target=dom0
dns.ClientMap * sys-fw  @adminvm allow target=dom0
```

In `sys-dns`, fetch it at boot. qrexec isn't ready that early, so retry
for a minute, in the background; add to `rc.local`:

```sh
( for _ in $(seq 60); do
    map=$(qrexec-client-vm dom0 dns.ClientMap 2>/dev/null) && [ -n "$map" ] &&
      { printf '%s\n' "$map" > /run/netsvc/clientmap; exit 0; }
    sleep 1
  done ) &
```

Now a quick view of who looked up what:

```sh
journalctl -u unbound -o cat -f | awk '
  BEGIN { while ((getline l < "/run/netsvc/clientmap") > 0) { split(l, a, " "); q[a[1]] = a[2] } }
  $2 == "query:" { print ($3 in q ? q[$3] : $3), $4, $5 }'
```

A map fetched once at boot goes stale as qubes start: disposables get new
addresses. The states install a small service in dom0 that listens for Qubes'
events (a qube added, removed, started, or its netvm or address changed)
and pushes a fresh map to `sys-dns` and `sys-fw` within a fraction of a
second, one push at a time so an older map can't land after a newer one.
They also add a logger that writes `/rw/dnslog/queries.log` with names in it,
rotated. For logging alone, refetching the map every minute is fine.
**For containment (step 8) it is not**: a stale map is a security
question there, so do it properly.

## Step 7: blocklists, without giving the resolver the internet

unbound reads blocklists as RPZ zones. Two good ones come from HaGeZi:
Multi PRO (ads, trackers, malware), and a list of the names of encrypted-DNS
servers, which stops an app from looking one up to get round you. List them
in `sys-dns`'s `/rw/config/unbound.d/rpz.conf`:

```
rpz:
    name: hagezi-pro.rpz.
    zonefile: /rw/config/unbound.d/rpz/hagezi-pro.zone
    rpz-log: yes
    rpz-log-name: hagezi-pro
rpz:
    name: hagezi-doh.rpz.
    zonefile: /rw/config/unbound.d/rpz/hagezi-doh.zone
    rpz-log: yes
    rpz-log-name: hagezi-doh
```

unbound won't start if a zone file is missing, so start each one empty:

```
$TTL 3600
@ SOA localhost. root.localhost. 1 28800 3600 259200 3600
  NS  localhost.
```

`sys-dns` needs only DNS, so it shouldn't download the lists itself. Fetch
each in a fresh disposable and pipe it through dom0 straight into
`sys-dns`. dom0 neither stores nor parses it:

```sh
qvm-run -p --dispvm=default-dvm \
  "curl -fsS --max-time 300 https://raw.githubusercontent.com/hagezi/dns-blocklists/main/rpz/pro.txt" </dev/null |
  qvm-run -p -u root sys-dns '/usr/libexec/dns-install-rpz hagezi-pro'
```

(The states use a disposable template of their own, `netsvc-dvm`,
contained to `raw.githubusercontent.com` by step 8, and a dom0 timer every
8 hours.)

**Check every list before you install it.** A blocklist is just a zone:
if someone poisons the list and puts an address record in it, unbound will
serve that address as the answer, for a name you rely on. So
`dns-install-rpz` in `sys-dns` accepts a list only if every record is a
blocking one: `name CNAME .` (NXDOMAIN), `name CNAME *.` (no data),
`rpz-passthru.` or `rpz-drop.`, plus the zone's own SOA and NS. Anything
else (an A record, a CNAME to a real name, a `$INCLUDE`) rejects the whole
list. It also rejects one with suspiciously few entries. Then it swaps the
file in and runs `unbound-control auth_zone_reload hagezi-pro.rpz.`; if
unbound won't load it, the old file goes back. Ours, with the full checks
(names, TTLs, the SOA's fields), is in [the source][src] as
`dns-install-rpz`. If you write your own, make it an allowlist of record
shapes, not a denylist of types.

Two notes. A name you want never blocked goes in an `allow.rpz.` zone
listed first (`name CNAME rpz-passthru.`); unbound uses the first zone that
matches. And blocking DoH servers by name only stops apps that look them
up: one with a built-in address isn't stopped. Turn DoH off in your
browsers' enterprise policies as well.

## Step 8: containment

Now the reason for all of this. Some qubes should reach a short list of
services and nothing else: a qube that runs untrusted code or automation,
one that holds an API token, the one you bank in. "This qube may only talk
to `api.example.com`" is easy to say and, as we saw, hard to enforce with
addresses: they rotate, they differ by region, a CDN serves thousands of
names from one.

The resolver is the one place that knows, at the moment it matters, that
"address X was just given to qube Q as the answer for allowed name N."
So we let the resolver tell the firewall. Here is the whole mechanism:

1. **A list.** For each contained qube, the names it may use: `name`
   matches that name only, `*.name` its subdomains. A disposable template
   on the list covers its disposables. Qubes not on the list stay open.
   The same file goes to `sys-dns` and `sys-fw`.
2. **unbound refuses.** A small Python module, first in unbound's module
   chain (`module-config: "python respip validator iterator"`), answers
   REFUSED when a contained qube asks for a name not on its list. The query
   never leaves `sys-dns`. That matters: without it, a qube with no
   permitted connections at all can still send data out as lookups of
   `<data>.attacker.example`, because an ordinary resolver will ask the
   attacker's nameserver for it.
3. **unbound reports its answers.** dnstap sends every reply to a socket:

   ```
   dnstap:
       dnstap-enable: yes
       dnstap-bidirectional: yes
       dnstap-socket-path: "/run/netsvc/dnstap.sock"
       dnstap-log-client-response-messages: yes
   ```

   A feed process in `sys-dns` reads it. For a contained qube whose
   question was on its list, it sends `(qube address, answer address, TTL,
   name)` to `sys-fw` over qrexec.
4. **`sys-fw` opens exactly that pair**, for the answer's TTL (clamped to
   between 15 minutes and a day), in a timed set. Any new connection from
   a contained qube that isn't in the set is dropped and logged:

   ```
     set open    { type ipv4_addr; }                                  # every qube not contained
     set allowed { type ipv4_addr . ipv4_addr; flags timeout; }       # (contained qube, destination)

     # in chain forward:
     iifgroup 2 ct state new ip saddr != @open ip daddr != $sysdns ip saddr . ip daddr != @allowed limit rate 5/second log prefix "sysfw-contained "
     iifgroup 2 ct state new ip saddr != @open ip daddr != $sysdns ip saddr . ip daddr != @allowed counter drop
   ```

   A connection to an address the qube made up, or found in a file, never
   matches. Connections already open carry on when a pair expires.

Note the direction of the sets: `sys-fw` lists who is **open**, and
everyone else is contained. A qube missing from the map, a brand-new
disposable before dom0 has pushed the map, is contained, and the
resolver's module treats it the same way. Gaps fail closed. `sys-fw`
rebuilds `open` from the map and the list every time either changes, in
one atomic nft transaction.

### Don't trust the resolver too much

`sys-dns` parses hostile input, so assume it can be compromised, and make
`sys-fw` check what it's asked. The qrexec service in `sys-fw`
(`netsvc.Allow`) refuses, and logs, any pair:

- whose qube is open, or isn't in the map;
- whose destination is private, loopback, link-local, multicast or
  reserved;
- that would give one qube more than 256 pairs.

And only `sys-dns` may call it, as root, without starting `sys-fw` if you
shut it down on purpose:

```
netsvc.Allow * sys-dns sys-fw allow user=root autostart=no
```

So a compromised resolver can widen a contained qube's reach on the
internet, but it can't open your LAN, or your other qubes, to it.

### Close the side doors

This is the part that's easy to miss. Qubes' default policy lets any qube
start a disposable and run a command, open a URL or open a file in it. The
disposable isn't contained. So a contained qube can reach the whole network
through one, past `sys-dns` and `sys-fw` entirely. We found this by testing
it: a contained qube couldn't look up `www.debian.org`, and fetched it
fine through a disposable.

For every contained qube, take its disposables away and deny the services
that cross out of it, ahead of Qubes' defaults. In dom0:

```sh
qvm-prefs <qube> default_dispvm ''
```

and in `/etc/qubes/policy.d/30-netsvc-disposables.policy`, for each contained
`<qube>` (and with `@dispvm:<qube>` as the source too, if it is a
disposable template):

```
qubes.VMShell     * <qube> @anyvm deny
qubes.VMExec      * <qube> @anyvm deny
qubes.VMExecGUI   * <qube> @anyvm deny
qubes.StartApp    * <qube> @anyvm deny
qubes.OpenURL     * <qube> @anyvm deny
qubes.OpenInVM    * <qube> @anyvm deny
qubes.PdfConvert  * <qube> @anyvm deny
qubes.GetImageRGBA * <qube> @anyvm deny
```

`@anyvm`, not just `@dispvm`: for other targets the default is to ask you
in a dom0 dialog, and a compromised qube can ask as often as it likes
until you click yes. That's the list of services Qubes 4.3.2's default
policy allows from any qube to a disposable; check yours. The cost: a
contained qube can't open links or files anywhere else. Do the same for
qubes with no network at all, such as a password vault, or "offline"
doesn't mean much.

Also, a contained qube is only contained while it's behind `sys-fw`.
Check regularly that nothing on your list has another netvm.

### Revoking a name

Taking a name off a qube's list should take effect now, not when the
pairs expire. Our feed remembers which name opened each pair, and when the
list changes it tells `sys-fw` each qube's current names; `sys-fw` deletes
the pairs only a removed name needed. If `sys-fw` was unreachable in
between, the feed replays its pairs on reconnect, then the names, so a
removal still lands.

### The code

The three programs, the unbound module (about 60 lines), the feed (about
430) and `netsvc.Allow` (about 200), share one small file that decides who
is contained, so they can't disagree. They're in [the source][src], in
`salt/netsvc/files/`, as `unbound_policy.py`, `dns-feed`, `netsvc.Allow`
and `netsvc_policy.py`, with the map pusher (`netsvc-clientmap-pusher`) and
`netsvc-fw-sync`. The appendix says how to install them.

### Try it

Make a test qube, contain it to `example.com`, and from inside it:

```sh
curl -sS -o /dev/null -w '%{http_code}\n' https://example.com      # 200 (or similar)
curl -sS -m5 https://github.com || echo blocked                     # refused at DNS
dig fresh-$RANDOM.example.net | grep status                       # REFUSED: not on its list
curl -sS -m5 http://1.1.1.1/ || echo blocked                        # no lookup, no pair: dropped
echo 'echo REACHED' | qrexec-client-vm @dispvm qubes.VMShell         # denied
```

The first connection to each new address is about a second late: the
answer reaches the qube a few milliseconds before `sys-fw` has the pair, so
the first packet is dropped and the kernel's retry gets through.

## What it costs, and what it doesn't do

- **`sys-dns` is a single point of failure.** When it's down, every lookup
  fails, by design: nothing falls back to the LAN.
- **An allowed name opens an address, not a name.** If your allowed name
  sits on a shared CDN address, every other site on that address is
  reachable for the pair's lifetime. Containment limits a qube to
  addresses, not to websites.
- **Open qubes can still connect to any address they know**, and use DoH
  to a server they know by address. Only contained qubes are held to their
  names.
- **IPv4 only.** Forwarded IPv6 is dropped, which is the safe way round.
- **Some changes need care**: Qubes' chain names (`custom-input`,
  `custom-forward`), unit names in the boot order, and the default
  policy's list of services can change between releases. Re-test after
  upgrading.

What you get for it: one resolver you run, that checks signatures, keeps
the LAN's resolver and your ISP out of your lookups (or sends them over
TLS to one you chose), logs every lookup by qube, blocks what you choose
for everyone, and lets you say of any qube "this one talks to these names
and nothing else", and have it hold even if the qube, or the resolver, is
compromised.

## Appendix: the Salt states

The states are in [the repository][src], with a README covering the same
ground in brief. They build exactly what this post describes, with the
files named as they are here, plus the parts the post only describes.

| Post | State | What it adds over the by-hand version |
|---|---|---|
| 1. The template | `netsvc.create`, `netsvc.template` | `dnscrypt-proxy`, for the optional DNSCrypt upstream |
| 2. The two qubes | `netsvc.create` | no audio, no GUI; `netsvc-dvm` |
| 3. `sys-dns` answers | `netsvc.sys-dns` | the upstream switch (`recursion`, `dot`, `dnscrypt`) as one setting |
| 4. `sys-fw`'s rules | `netsvc.template`, `netsvc.sys-fw` | the containment sets and rules from step 8 |
| 5. Switch the default | `netsvc.switch`, `netsvc.revert` | going back as one command |
| 6. Which qube asked | `netsvc.dom0`, `netsvc.sys-dns` | the event-driven map pusher; `/rw/dnslog/queries.log`, rotated |
| 7. Blocklists | `netsvc.dom0`, `netsvc.sys-dns`, `netsvc.blocklists` | the full checker (`dns-install-rpz`), the 8-hour timer, an allowlist |
| 8. Containment | `netsvc.sys-dns`, `netsvc.sys-fw`, `netsvc.dom0`, `netsvc.disposables` | the module, the feed, `netsvc.Allow`, revocation; `netsvc-why` |

And three commands in dom0: `netsvc-check` (anything that bypasses
`sys-fw`), `netsvc-selftest` (the whole thing, end to end, against a
contained test qube from `netsvc.test`), and `netsvc-why <qube>` (what a
contained qube was refused, and what to add to its list).

What the states don't do, and the post doesn't either: they leave updates
and the clock as Qubes set them, so templates, dom0 and the clock still look
names up through `sys-net` and the LAN's resolver.

**Installing them**, in short (the README has the details):

1. Clone the repository in a qube, and read it. Everything in it runs as
   root in dom0.
2. In `salt/netsvc/`, set which qubes to contain (`containment.jinja`), the
   upstream (`sys-dns.sls`) and the blocklists (`blocklists.jinja`).
3. Copy `salt/` into dom0's `/srv/salt/` through a pipe
   (`qvm-run -p <qube> 'tar -C qubes-sys-dns -cf - salt'`), list the archive
   before unpacking it, and unpack it.
4. Run `sudo sh /srv/salt/netsvc/deploy.sh`. It is safe to run again after
   any change.
5. Run `netsvc-check`; then `sudo qubesctl state.sls netsvc.test` and
   `netsvc-selftest`.

[src]: <LINK TO THE REPOSITORY>
