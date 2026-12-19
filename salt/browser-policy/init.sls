# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# browser-policy
# ==============
# Locked policies for Firefox, Brave (and Brave Origin), Chrome and Chromium:
#   - DNS-over-HTTPS off, so lookups go through the system resolver (sys-dns)
#   - no saved passwords, no saved credit cards, no address or form autofill
# Safe in templates where a browser isn't installed: the file waits for it.
#
# Execute (dom0), once per template in netsvc/config.jinja's
# browser_templates:
#   sudo qubesctl --skip-dom0 --targets=<template> state.sls browser-policy
# then shut the template down; app qubes pick it up when they restart.
#
# Firefox reads only one policies.json, so other Firefox policies go here too.
##

# Firefox and Firefox ESR (Fedora and Debian both read this path).
/etc/firefox/policies/policies.json:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        {
          "policies": {
            "DNSOverHTTPS": {
              "Enabled": false,
              "Locked": true
            },
            "PasswordManagerEnabled": false,
            "OfferToSaveLogins": false,
            "AutofillCreditCardEnabled": false,
            "AutofillAddressEnabled": false,
            "DisableFormHistory": true
          }
        }

# Chromium-based browsers. Managed policies are locked by definition.
{% for dir in [
  '/etc/brave/policies/managed',
  '/etc/opt/chrome/policies/managed',
  '/etc/chromium/policies/managed',
] %}
{{ dir }}/doh-off.json:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        {
          "DnsOverHttpsMode": "off"
        }

{{ dir }}/no-saved-data.json:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        {
          "PasswordManagerEnabled": false,
          "AutofillCreditCardEnabled": false,
          "AutofillAddressEnabled": false
        }
{% endfor %}
