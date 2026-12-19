# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.template
# ===============
# Packages, unbound config, the query logger and the blocklist installer for
# the netsvc template (config.jinja). unbound and the logger only run in sys-dns (started from
# its rc.local).
#
# Execute (dom0):
#   sudo qubesctl --skip-dom0 --targets=<netsvc template> state.sls netsvc.template
##

netsvc-packages:
  pkg.installed:
    - pkgs:
      - qubes-core-agent-networking
      - nftables
      - unbound
      - bind-utils
      # dns-install-rpz checks the blocklists with awk; not certain in minimal.
      - gawk
      # For dns-feed to read DNS answers.
      - python3-dns
      # unbound's Python module (unboundmodule.py), for the containment policy.
      - python3-unbound
      # The optional DNSCrypt upstream (netsvc/sys-dns.sls).
      - dnscrypt-proxy

# The generic nftables service flushes the whole ruleset on start, reload and
# stop. sys-fw's rules depend on it staying off.
nftables:
  service.disabled:
    - require:
      - pkg: netsvc-packages

# dnscrypt-proxy only runs in sys-dns, started from rc.local when the
# upstream is DNSCrypt, with its own config. Keep the packaged units off.
dnscrypt-proxy-units-off:
  cmd.run:
    - name: systemctl disable --now dnscrypt-proxy.service dnscrypt-proxy.socket
    - onlyif: systemctl is-enabled dnscrypt-proxy.service dnscrypt-proxy.socket
    - require:
      - pkg: netsvc-packages

/etc/unbound/unbound.conf:
  file.managed:
    - source: salt://netsvc/files/unbound.conf
    - mode: '0644'
    - require:
      - pkg: netsvc-packages

# Not /usr/local: in app qubes that is per-qube (/rw/usrlocal), not the template.
/usr/libexec/dns-qube-log:
  file.managed:
    - source: salt://netsvc/files/dns-qube-log
    - mode: '0755'

/usr/libexec/dns-install-rpz:
  file.managed:
    - source: salt://netsvc/files/dns-install-rpz
    - mode: '0755'

# Containment: dns-feed (sys-dns) reads answers and opens sys-fw for contained
# qubes through netsvc.Allow; netsvc-fw-sync (sys-fw) keeps the set of open
# clients.
/usr/libexec/dns-feed:
  file.managed:
    - source: salt://netsvc/files/dns-feed
    - mode: '0755'

# The containment policy, read by dns-feed, netsvc.Allow and unbound's policy
# module. Not /usr/local (see above).
/usr/lib/netsvc/netsvc_policy.py:
  file.managed:
    - source: salt://netsvc/files/netsvc_policy.py
    - makedirs: true
    - mode: '0644'

/usr/lib/netsvc/unbound_policy.py:
  file.managed:
    - source: salt://netsvc/files/unbound_policy.py
    - makedirs: true
    - mode: '0644'

/etc/qubes-rpc/netsvc.Allow:
  file.managed:
    - source: salt://netsvc/files/netsvc.Allow
    - mode: '0755'

/usr/libexec/netsvc-fw-sync:
  file.managed:
    - source: salt://netsvc/files/netsvc-fw-sync
    - mode: '0755'

# sys-fw's rules, loaded at boot before any client can send, failing closed
# (netsvc-fw-load). Only sys-fw has the rules file, so in sys-dns and
# netsvc-dvm the unit is skipped. Before it, rc.local loaded them, which
# runs after the clients' vifs can come up and failed open.
/usr/libexec/netsvc-fw-load:
  file.managed:
    - source: salt://netsvc/files/netsvc-fw-load
    - mode: '0755'

/etc/systemd/system/netsvc-fw-rules.service:
  file.managed:
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.template).
        [Unit]
        Description=Load sys-fw's firewall rules, failing closed
        # Only in sys-fw (the template is shared with sys-dns and netsvc-dvm).
        ConditionPathExists=/rw/config/sys-fw.nft
        # Early: before the vif backend (xendriverdomain runs vif-route-qubes,
        # which lets a client send), Qubes' network setup and qrexec (dom0
        # starts the clients once sys-fw's qrexec is up). It ends up after
        # basic.target anyway, through qubes-iptables (qubes-antispoof is
        # after basic.target, and before qubes-iptables); no cycle. No
        # default dependencies all the same, so the unit adds no ordering of
        # its own beyond these lines: if Qubes moves qubes-iptables earlier,
        # the rules follow it.
        DefaultDependencies=no
        # sys-fw.nft adds to Qubes' table (ip qubes custom-forward). Wants=,
        # so the unit doesn't rely on others pulling qubes-iptables in.
        Wants=qubes-iptables.service
        After=qubes-iptables.service rw.mount local-fs.target systemd-journald.socket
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

netsvc-fw-rules-enabled:
  cmd.run:
    - name: systemctl enable netsvc-fw-rules.service
    - unless: systemctl is-enabled netsvc-fw-rules.service
    - require:
      - file: /etc/systemd/system/netsvc-fw-rules.service
      - file: /usr/libexec/netsvc-fw-load
      - file: /usr/libexec/netsvc-fw-sync
      - pkg: netsvc-packages

# Receive (and, at boot, fetch) the ip -> qube map from dom0, in sys-dns and
# sys-fw.
/usr/libexec/netsvc-fetch-clientmap:
  file.managed:
    - source: salt://netsvc/files/netsvc-fetch-clientmap
    - mode: '0755'

/etc/qubes-rpc/netsvc.ClientMap:
  file.managed:
    - source: salt://netsvc/files/netsvc.ClientMap
    - mode: '0755'
