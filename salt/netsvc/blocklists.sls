# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.blocklists
# =================
# Fetches every blocklist in blocklists.jinja now, each in a fresh netsvc-dvm
# disposable, and installs it in sys-dns. netsvc-blocklists.timer (from
# netsvc.dom0) does the same every 8 hours.
#
# Execute (dom0), after netsvc.dom0 and netsvc.sys-dns:
#   sudo qubesctl state.sls netsvc.blocklists
##

refresh-blocklists:
  cmd.run:
    - name: /usr/local/libexec/netsvc-refresh-blocklists
