# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.create
# =============
# Creates the network service qubes:
#   sys-net <-> sys-fw <-> app qubes
#                  |
#               sys-dns   (side qube, gets the clients' DNS by DNAT)
# plus netsvc-dvm (disposables behind sys-fw, contained; fetches blocklists).
# Qubes' own sys-firewall chain is left as it is.
#
# Execute (dom0):
#   sudo qubesctl state.sls netsvc.create
#
# The full order is in deploy.sh (sudo sh /srv/salt/netsvc/deploy.sh).
# Template names are in config.jinja.
##
{% from 'netsvc/config.jinja' import netsvc %}

netsvc-base-template:
  qvm.template_installed:
    - name: {{ netsvc.base_template }}

{{ netsvc.template }}:
  qvm.clone:
    - source: {{ netsvc.base_template }}
    - require:
      - qvm: netsvc-base-template

# A clone Salt can make again, so left out of backups.
netsvc-template-backups-{{ netsvc.template }}:
  cmd.run:
    - name: qvm-prefs -- {{ netsvc.template }} include_in_backups False
    - unless: test "$(qvm-prefs -- {{ netsvc.template }} include_in_backups)" = False
    - require:
      - qvm: {{ netsvc.template }}

sys-fw:
  qvm.vm:
    - present:
      - template: {{ netsvc.template }}
      - label: green
    - prefs:
      # Rebuilt by Salt, so left out of backups.
      - include_in_backups: False
      - template: {{ netsvc.template }}
      - netvm: sys-net
      - provides-network: true
      - memory: 500
      # No sound, and no GUI: it never shows a window.
      - audiovm: ""
    - service:
      # Our own nftables rules replace the Qubes firewall service here.
      - disable:
        - qubes-firewall
    - features:
      - enable:
        - servicevm
      - disable:
        - gui
    - require:
      - qvm: {{ netsvc.template }}

sys-dns:
  qvm.vm:
    - present:
      - template: {{ netsvc.template }}
      - label: green
    - prefs:
      # Rebuilt by Salt, so left out of backups.
      - include_in_backups: False
      - template: {{ netsvc.template }}
      - netvm: sys-fw
      # Fixed, so sys-fw's DNAT rule can name it.
      - ip: 10.137.0.53
      - memory: 500
      # Starting sys-dns starts sys-fw and sys-net with it.
      - autostart: true
      # No sound, and no GUI: it never shows a window.
      - audiovm: ""
    - features:
      - enable:
        - servicevm
      - disable:
        - gui
    - require:
      - qvm: sys-fw

# Disposables from this land behind sys-fw: qvm-run --dispvm=netsvc-dvm
# Used to fetch blocklists, and for tests.
netsvc-dvm:
  qvm.vm:
    - present:
      - template: {{ netsvc.template }}
      - label: red
    - prefs:
      # Rebuilt by Salt, so left out of backups.
      - include_in_backups: False
      - template: {{ netsvc.template }}
      - netvm: sys-fw
      - template-for-dispvms: true
      - audiovm: ""
    - require:
      - qvm: sys-fw
