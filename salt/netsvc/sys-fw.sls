# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.sys-fw
# =============
# Installs our rules (loaded at boot by netsvc-fw-rules.service, from
# netsvc.template; by rc.local only if that didn't), and keeps the
# containment policy (containment.jinja) and the set of open clients in step
# with it.
#
# Execute (dom0):
#   sudo qubesctl --skip-dom0 --targets=sys-fw state.sls netsvc.sys-fw
##
{% from 'netsvc/containment.jinja' import contained %}

/rw/config/sys-fw.nft:
  file.managed:
    - source: salt://netsvc/files/sys-fw.nft
    - mode: '0644'

/rw/config/rc.local:
  file.managed:
    - mode: '0755'
    - contents: |
        #!/bin/sh
        # Managed by Salt (netsvc.sys-fw).
        # The rules are loaded earlier, failing closed, by netsvc-fw-rules.service
        # (netsvc.template). If they aren't in (it was skipped, or a template
        # without it), load them now.
        if ! nft list table ip sysfw >/dev/null 2>&1; then
          if [ -x /usr/libexec/netsvc-fw-load ]; then
            /usr/libexec/netsvc-fw-load
          else
            nft -f /rw/config/sys-fw.nft
          fi
        fi
        # The ip -> qube map; dom0 pushes updates (netsvc.ClientMap), and each
        # one rebuilds the set of open clients (on-clientmap).
        mkdir -p /run/netsvc
        /usr/libexec/netsvc-fetch-clientmap &

/rw/config/netsvc/on-clientmap:
  file.managed:
    - makedirs: true
    - mode: '0755'
    - contents: |
        #!/bin/sh
        # Managed by Salt (netsvc.sys-fw). Run by netsvc.ClientMap.
        exec /usr/libexec/netsvc-fw-sync

/rw/config/netsvc/contained:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.sys-fw), from containment.jinja.
{%- for name, patterns in contained.items() %}
        {{ name }} {{ patterns | join(' ') }}
{%- endfor %}

netsvc-fw-sync:
  cmd.run:
    - name: /usr/libexec/netsvc-fw-sync
    - onchanges:
      - file: /rw/config/netsvc/contained
