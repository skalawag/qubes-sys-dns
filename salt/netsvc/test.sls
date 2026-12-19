# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.test
# ===========
# contain-test: a contained test qube for containment (its names are in
# containment.jinja). Not autostarted; safe to remove.
#
# Execute (dom0):
#   sudo qubesctl state.sls netsvc.test
##
{% from 'netsvc/config.jinja' import netsvc %}

contain-test:
  qvm.vm:
    - present:
      - template: {{ netsvc.template }}
      - label: red
    - prefs:
      # Rebuilt by Salt, so left out of backups.
      - include_in_backups: False
      - netvm: sys-fw
      - audiovm: ""
