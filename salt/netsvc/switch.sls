# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.switch
# =============
# Makes sys-fw the default network path. Qubes' own
# sys-firewall stays installed, without autostart, as the fallback.
#
#   - default_netvm -> sys-fw (moves every qube that uses the default,
#     including default-dvm and so ordinary disposables)
#   - sys-whonix -> sys-fw (Tor still resolves names itself)
#   - sys-firewall autostart off
#
# Updates and the clock are left as Qubes set them: templates update through
# the proxy in sys-net, dom0 through updatevm, the clock syncs in clockvm. Their
# lookups use the LAN's resolver, not sys-dns. To send them through sys-dns
# too, run an update proxy qube behind sys-fw and point the UpdatesProxy
# policy, updatevm and clockvm at it. (With DNSSEC, a clock that is days off
# breaks validation, so the clock's own lookups then fail: keep that in mind.)
#
# Execute (dom0), with sys-dns running:
#   sudo qubesctl state.sls netsvc.switch
#
# To fall back: sudo qubesctl state.sls netsvc.revert (by hand: qvm-start
# sys-firewall; qubes-prefs default_netvm sys-firewall; set sys-whonix's netvm
# back).
##

default-netvm-sys-fw:
  cmd.run:
    - name: qubes-prefs default_netvm sys-fw
    - unless: test "$(qubes-prefs default_netvm)" = sys-fw

# Only if Whonix is installed.
{% if salt['cmd.retcode']('qvm-check --quiet sys-whonix') == 0 %}
sys-whonix:
  qvm.vm:
    - prefs:
      - netvm: sys-fw
{% endif %}

sys-firewall:
  qvm.vm:
    - prefs:
      - autostart: false
