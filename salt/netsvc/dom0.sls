# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.dom0
# ===========
# dom0's side of the network services:
#   - dns.ClientMap (the ip -> qube map) and netsvc-clientmap-pusher, which
#     sends it to sys-dns and sys-fw whenever it may change
#   - the blocklist refresh: netsvc-refresh-blocklists, every 8 hours
#   - netsvc-check, which lists anything that bypasses sys-fw
#   - netsvc-selftest, which tests the whole thing end to end
#   - netsvc-why, which says why a page failed in a contained qube
#   - qrexec policy for all of these, and the netsvc template's update proxy
#
# On a fresh system apply netsvc.template first (see netsvc.create).
#
# Execute (dom0):
#   sudo qubesctl state.sls netsvc.dom0
##
{% from 'netsvc/blocklists.jinja' import blocklists %}
{% from 'netsvc/config.jinja' import netsvc %}
{% from 'netsvc/containment.jinja' import contained %}

/etc/qubes-rpc/dns.ClientMap:
  file.managed:
    - source: salt://netsvc/files/dns.ClientMap
    - mode: '0755'

/usr/local/libexec/netsvc-clientmap-pusher:
  file.managed:
    - source: salt://netsvc/files/netsvc-clientmap-pusher
    - makedirs: true
    - mode: '0755'

/etc/systemd/system/netsvc-clientmap-pusher.service:
  file.managed:
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.dom0).
        [Unit]
        Description=Push the ip -> qube map to sys-dns and sys-fw
        After=qubesd.service
        Requires=qubesd.service

        [Service]
        ExecStart=/usr/local/libexec/netsvc-clientmap-pusher
        Restart=always
        RestartSec=5

        [Install]
        WantedBy=multi-user.target

netsvc-clientmap-pusher:
  service.running:
    - enable: true
    - watch:
      - file: /usr/local/libexec/netsvc-clientmap-pusher
      - file: /etc/systemd/system/netsvc-clientmap-pusher.service
      - file: /etc/qubes-rpc/dns.ClientMap

# Lists anything that bypasses sys-fw: run `netsvc-check` in dom0.
/usr/local/bin/netsvc-check:
  file.managed:
    - source: salt://netsvc/files/netsvc-check
    - mode: '0755'

# The contained qubes and disposable templates (containment.jinja), for
# netsvc-check: each must have sys-fw as its netvm.
/etc/netsvc/contained:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.dom0), from containment.jinja.
{%- for name in contained %}
        {{ name }}
{%- endfor %}

# Tests the services end to end: run `netsvc-selftest` in dom0 (--quick,
# --full).
/usr/local/bin/netsvc-selftest:
  file.managed:
    - source: salt://netsvc/files/netsvc-selftest
    - mode: '0755'

# Says what sys-dns and sys-fw refused a contained qube: `netsvc-why QUBE`.
/usr/local/bin/netsvc-why:
  file.managed:
    - source: salt://netsvc/files/netsvc-why
    - mode: '0755'

/etc/netsvc/blocklists:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
{%- for name, url in blocklists.items() %}
        {{ name }} {{ url }}
{%- endfor %}

/usr/local/libexec/netsvc-fetch-blocklist:
  file.managed:
    - source: salt://netsvc/files/netsvc-fetch-blocklist
    - makedirs: true
    - mode: '0755'

/usr/local/libexec/netsvc-refresh-blocklists:
  file.managed:
    - source: salt://netsvc/files/netsvc-refresh-blocklists
    - makedirs: true
    - mode: '0755'

/etc/systemd/system/netsvc-blocklists.service:
  file.managed:
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.dom0).
        [Unit]
        Description=Refresh sys-dns's blocklists
        After=qubesd.service

        [Service]
        Type=oneshot
        ExecStart=/usr/local/libexec/netsvc-refresh-blocklists

/etc/systemd/system/netsvc-blocklists.timer:
  file.managed:
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.dom0). HaGeZi's lists say they expire after
        # 8 hours.
        [Unit]
        Description=Refresh sys-dns's blocklists every 8 hours

        [Timer]
        OnBootSec=15min
        OnUnitActiveSec=8h
        RandomizedDelaySec=15min
        Persistent=true

        [Install]
        WantedBy=timers.target

netsvc-blocklists.timer:
  service.running:
    - enable: true
    - watch:
      - file: /etc/systemd/system/netsvc-blocklists.timer
      - file: /etc/systemd/system/netsvc-blocklists.service

/etc/qubes/policy.d/30-netsvc.policy:
  file.managed:
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.dom0).
        # sys-dns and sys-fw fetch the ip -> qube map at boot (dom0 pushes
        # updates afterwards).
        dns.ClientMap * sys-dns @adminvm allow target=dom0
        dns.ClientMap * sys-fw @adminvm allow target=dom0
        # sys-dns opens sys-fw for contained qubes (containment); nft needs root.
        # No autostart: dns-feed retries every few seconds, and that must
        # not start a sys-fw that was shut down on purpose.
        netsvc.Allow * sys-dns sys-fw allow user=root autostart=no
