# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.revert
# ===============
# Undoes netsvc.switch: the stock Qubes chain (sys-firewall, and the proxy
# in sys-net) becomes the default path again. sys-fw, sys-dns
# and the rest stay installed and untouched, so netsvc.switch puts
# everything back.
#
#   - default_netvm -> sys-firewall (moves every qube that uses the
#     default, including default-dvm)
#   - sys-whonix -> sys-firewall
#   - sys-firewall started first (Qubes won't point a running qube at a
#     netvm that isn't running)
#
# What it does not do: a qube whose netvm was set to sys-fw by hand (not
# by following the default) stays behind sys-fw. The last step lists them
# with the command to move each one. Contained qubes are only contained
# while they are behind sys-fw. sys-firewall's autostart stays as it is.
# netsvc-check will report the new state as bypasses; that is expected.
#
# Execute (dom0):
#   sudo qubesctl state.sls netsvc.revert
# Back again:
#   sudo qubesctl state.sls netsvc.switch
##

# First: Qubes won't point a running qube at a netvm that isn't running.
start-sys-firewall:
  cmd.run:
    - name: qvm-start sys-firewall
    - unless: qvm-check --quiet --running sys-firewall

default-netvm-sys-firewall:
  cmd.run:
    - name: qubes-prefs default_netvm sys-firewall
    - unless: test "$(qubes-prefs default_netvm)" = sys-firewall
    - require:
      - cmd: start-sys-firewall

# Only if Whonix is installed.
{% if salt['cmd.retcode']('qvm-check --quiet sys-whonix') == 0 %}
sys-whonix:
  qvm.vm:
    - prefs:
      - netvm: sys-firewall
    - require:
      - cmd: start-sys-firewall
{% endif %}

# Qubes that still sit behind sys-fw. The ones netsvc.create makes on
# purpose are not listed.
still-behind-sys-fw:
  cmd.run:
    - name: |
        for vm in $(qvm-ls --raw-list); do
          case "$vm" in dom0|sys-fw|sys-dns|netsvc-dvm|contain-test) continue ;; esac
          [ "$(qvm-prefs "$vm" netvm 2>/dev/null)" = sys-fw ] &&
            echo "still behind sys-fw: $vm  (qvm-prefs $vm netvm sys-firewall)"
        done
        true
