# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.disposables
# ==================
# Contained qubes may not use disposables. Qubes' own policy
# (90-default.policy) lets any qube start a new disposable and run commands in
# it, open a URL or a file in it, and the like (qubes.VMShell, qubes.OpenURL
# and others, to @dispvm). That disposable comes from the caller's
# default_dispvm, normally default-dvm, which is not contained. So a contained
# qube could reach the whole network through a disposable it starts, past
# sys-dns and sys-fw. Found on 2026-11-22: from contain-test,
# `qvm-run-vm --dispvm 'curl https://www.debian.org/'` answered 200 while
# contain-test itself couldn't look the name up.
#
# For every qube in netsvc/containment.jinja that exists, and, if
# lock_offline is on in config.jinja, every offline qube (below), two locks:
#   - default_dispvm is none, so there is no disposable to start;
#   - a policy file denies those services from it (and, for a disposable
#     template on the list, from its disposables) to any target, ahead of
#     90-default. Any target, not just @dispvm: 90-default answers the rest
#     (a named disposable such as @dispvm:default-dvm, or another qube) with
#     `ask`, a dom0 dialog that would send the URL or file out past
#     containment if you clicked allow, and that a compromised qube could
#     repeat until you did. The deny holds even if a pref is changed back.
# A side effect: a contained qube can't open links or files in a disposable or
# in another qube. To exempt a qube,
# take it off the containment list; it is then open anyway.
#
# Execute (dom0), after any change to the containment list:
#   sudo qubesctl state.sls netsvc.disposables
# (netsvc/deploy.sh runs it.)
##
{% from 'netsvc/containment.jinja' import contained %}
{% from 'netsvc/config.jinja' import netsvc %}
{# Every service 90-default.policy allows from @anyvm to @dispvm (checked on
   Qubes 4.3.2). #}
{% set services = [
  'qubes.VMShell', 'qubes.VMExec', 'qubes.VMExecGUI', 'qubes.StartApp',
  'qubes.OpenURL', 'qubes.OpenInVM', 'qubes.PdfConvert', 'qubes.GetImageRGBA',
] %}

{# The names on the list that are disposable templates (their disposables
   are contained too), asked of dom0 when this is rendered. #}
{% set dvm_templates = [] %}
{% for name in contained | sort %}
{# A qube that doesn't exist yet (built by a later phase) has no such pref:
   qvm-prefs then exits 2, which Salt logs as an ERROR and deploy.sh reads as a
   failure. `|| true` makes a missing qube simply not a disposable template. #}
{%- if salt['cmd.run']('qvm-prefs -- ' ~ name ~ ' template_for_dispvms 2>/dev/null || true', python_shell=True) == 'True' %}
{%- do dvm_templates.append(name) %}
{%- endif %}
{%- endfor %}
{# Offline qubes get the same locks: an app qube, named disposable or
   standalone with no netvm (a password vault, sys-usb, default-mgmt-dvm)
   could otherwise
   hand data to a networked disposable, so "offline" wouldn't hold. Qubes that
   serve network to some qube (sys-net) have it anyway and are
   left out, as are templates. (provides_network isn't the test: Qubes sets
   it on sys-usb, which serves nobody.) Decided in dom0 each time this runs, so a new offline qube
   is covered at the next run; run it again after changing a qube's netvm.
   An offline disposable template (dvm-offline; default-mgmt-dvm, whose
   disposables run Salt) gets both locks itself; only the deny for its
   disposables (@dispvm:<name>) is left out. #}
{% set offline_cmd = "used=$(qvm-ls --raw-data --fields NETVM | sort -u); qvm-ls --raw-data --fields NAME,CLASS,NETVM | awk -F'|' '$3 == \"-\" && ($2 == \"AppVM\" || $2 == \"DispVM\" || $2 == \"StandaloneVM\") {print $1}' | while read -r q; do printf '%s\\n' \"$used\" | grep -qxF -- \"$q\" || echo \"$q\"; done" %}
{% if netsvc.lock_offline %}
{% set offline = salt['cmd.run'](offline_cmd, python_shell=True).split() | reject('in', contained) | list %}
{% else %}
{% set offline = [] %}
{% endif %}
{% set locked = (contained | list) + offline %}

{% for name in locked | sort %}
netsvc-disposables-none-{{ name }}:
  cmd.run:
    # The check is in the command, not in an unless guard: Salt logs a failed
    # unless as an ERROR, which made deploy.sh stop on a harmless "already
    # none". This exits 0 when the pref is already empty; if reading it fails,
    # it sets the pref anyway, and a failure of that set fails the state.
    - name: 'v=$(qvm-prefs -- {{ name }} default_dispvm) && [ -z "$v" ] || qvm-prefs -- {{ name }} default_dispvm '''''
    - onlyif: qvm-check -q -- {{ name }}
{% endfor %}

netsvc-disposables-policy:
  file.managed:
    - name: /etc/qubes/policy.d/30-netsvc-disposables.policy
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.disposables). Contained and offline qubes
        # (and the disposables of a contained disposable template) may not run
        # commands in, or open URLs and files in, a disposable or another
        # qube: it would not be contained. 90-default would allow @dispvm and
        # ask for the rest.
        # Offline qubes (no netvm, serving network to nobody), decided when the
        # state ran: {{ offline | sort | join(', ') or 'none' }}.
        # lock_offline: {{ netsvc.lock_offline }}
{%- for name in locked | sort %}
{%- for s in services %}
        {{ s }} * {{ name }} @anyvm deny
{%- if name in dvm_templates %}
        {{ s }} * @dispvm:{{ name }} @anyvm deny
{%- endif %}
{%- endfor %}
{%- endfor %}
