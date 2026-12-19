# -*- coding: utf-8 -*-
# vim: set syntax=yaml ts=2 sw=2 sts=2 et :
##
# netsvc.sys-dns
# ==============
# Opens port 53 and starts unbound, the query logger and the containment feed
# (dns-feed) at boot. All come from the template. Logs: /rw/dnslog/queries.log
# and /rw/dnslog/containment.log.
#
# The upstream switch: set `upstream` below to 'recursion' (from the root
# servers), 'dot' (forward over DNS-over-TLS to `dot_servers`) or 'dnscrypt'
# (forward to dnscrypt-proxy, which talks DNSCrypt to `dnscrypt_servers`,
# through the anonymizing `dnscrypt_relays`), then apply and restart sys-dns.
# DNSSEC is validated in sys-dns in every case.
#
# Blocklists (RPZ) and the allowlist are set in blocklists.jinja. This state
# writes unbound's config for them; netsvc.blocklists fetches the lists.
#
# Execute (dom0):
#   sudo qubesctl --skip-dom0 --targets=sys-dns state.sls netsvc.sys-dns
##
{% from 'netsvc/blocklists.jinja' import blocklists, allow %}
{% from 'netsvc/containment.jinja' import contained %}

# dns-feed re-reads this whenever it changes.
/rw/config/netsvc/contained:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.sys-dns), from containment.jinja.
{%- for name, patterns in contained.items() %}
        {{ name }} {{ patterns | join(' ') }}
{%- endfor %}

{% set upstream = 'recursion' %}
{% set dot_servers = [
  '9.9.9.9@853#dns.quad9.net',
  '149.112.112.112@853#dns.quad9.net',
] %}

# DNSCrypt: dnscrypt-proxy listens on 127.0.0.1:5300 and unbound forwards to
# it. Servers and relays are given as stamps (sdns://...), so nothing has to
# be downloaded or looked up first. Stamps come from
# https://github.com/DNSCrypt/dnscrypt-resolvers (v3/public-resolvers.md for
# servers, v3/relays.md for relays). A relay hides this network's address from
# the server, so the server sees only the relay. Relay and server must be run
# by different operators, or the relay hides nothing.
{% set dnscrypt_servers = {
  'quad9-dnscrypt-ip4-filter-pri': 'sdns://AQMAAAAAAAAADDkuOS45Ljk6ODQ0MyBnyEe4yHWM0SAkVUO-dWdG3zTfHYTAC4xHA2jfgh2GPhkyLmRuc2NyeXB0LWNlcnQucXVhZDkubmV0',
} %}
{% set dnscrypt_relays = [
  'sdns://gRExODUuMTA3LjgwLjg0OjQ0Mw',
  'sdns://gQ8xNDYuNzAuODIuMzo0NDM',
] %}

/rw/config/dnscrypt-proxy.toml:
  file.managed:
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.sys-dns). Used only when upstream = 'dnscrypt'.
        listen_addresses = ['127.0.0.1:5300']
        server_names = [{% for name in dnscrypt_servers %}'{{ name }}'{% if not loop.last %}, {% endif %}{% endfor %}]
        ipv6_servers = false
        block_ipv6 = true
        dnscrypt_servers = true
        doh_servers = false
        require_dnssec = false
        require_nolog = true
        require_nofilter = false
        # unbound caches and validates; this only carries queries.
        cache = false
        ignore_system_dns = true
        use_syslog = true
        user_name = 'nobody'

        [anonymized_dns]
        routes = [
{%- for name in dnscrypt_servers %}
          { server_name = '{{ name }}', via = [{% for relay in dnscrypt_relays %}'{{ relay }}'{% if not loop.last %}, {% endif %}{% endfor %}] }{% if not loop.last %},{% endif %}
{%- endfor %}
        ]
        skip_incompatible = true

        [static]
{%- for name, stamp in dnscrypt_servers.items() %}
          [static.'{{ name }}']
          stamp = '{{ stamp }}'
{%- endfor %}

/rw/config/unbound.d/upstream.conf:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.sys-dns): upstream = {{ upstream }}
{%- if upstream == 'dot' %}
        server:
            tls-cert-bundle: "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem"
        forward-zone:
            name: "."
            forward-tls-upstream: yes
{%- for addr in dot_servers %}
            forward-addr: {{ addr }}
{%- endfor %}
{%- elif upstream == 'dnscrypt' %}
        server:
            do-not-query-localhost: no
        forward-zone:
            name: "."
            forward-addr: 127.0.0.1@5300
{%- elif upstream != 'recursion' %}
{{ raise('upstream must be recursion, dot or dnscrypt') }}
{%- endif %}

# Containment in DNS: a contained qube is answered only for the
# names on its list. Set dns_containment to false to switch the module off
# (apply this state and restart sys-dns).
{% set dns_containment = true %}
# Names that may resolve to private addresses (see private-address in
# unbound.conf), with their subdomains, e.g. ['nas.example.net'].
{% set private_domains = [] %}

/rw/config/unbound.d/policy.conf:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.sys-dns).
{%- if dns_containment %}
        server:
            module-config: "python respip validator iterator"
        python:
            python-script: /usr/lib/netsvc/unbound_policy.py
{%- endif %}

/rw/config/unbound.d/private.conf:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.sys-dns).
{%- if private_domains %}
        server:
{%- for name in private_domains %}
            private-domain: "{{ name }}"
{%- endfor %}
{%- endif %}

# The allowlist comes first: unbound uses the first RPZ zone that matches.
/rw/config/unbound.d/rpz.conf:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        # Managed by Salt (netsvc.sys-dns).
        rpz:
            name: allow.rpz.
            zonefile: /rw/config/unbound.d/rpz/allow.zone
            rpz-log: yes
            rpz-log-name: allow
{%- for name in blocklists %}
        rpz:
            name: {{ name }}.rpz.
            zonefile: /rw/config/unbound.d/rpz/{{ name }}.zone
            rpz-log: yes
            rpz-log-name: {{ name }}
{%- endfor %}

/rw/config/unbound.d/rpz/allow.zone:
  file.managed:
    - makedirs: true
    - mode: '0644'
    - contents: |
        ; Managed by Salt (netsvc.sys-dns): names never blocked.
        $TTL 3600
        @ SOA localhost. root.localhost. 1 28800 3600 259200 3600
          NS  localhost.
{%- for name in allow %}
        {{ name }} CNAME rpz-passthru.
        *.{{ name }} CNAME rpz-passthru.
{%- endfor %}

# An empty zone until netsvc.blocklists installs the real one, so unbound
# starts either way. Never overwrites a list that's there.
{% for name in blocklists %}
/rw/config/unbound.d/rpz/{{ name }}.zone:
  file.managed:
    - replace: false
    - mode: '0644'
    - contents: |
        $TTL 3600
        @ SOA localhost. root.localhost. 1 28800 3600 259200 3600
          NS  localhost.
    - require:
      - file: /rw/config/unbound.d/rpz/allow.zone
{% endfor %}

restart-unbound:
  cmd.run:
    - name: systemctl try-restart unbound
    - onchanges:
      - file: /rw/config/unbound.d/upstream.conf
      - file: /rw/config/unbound.d/rpz.conf
      - file: /rw/config/unbound.d/policy.conf
      - file: /rw/config/unbound.d/private.conf
      - file: /rw/config/unbound.d/rpz/allow.zone

/rw/config/rc.local:
  file.managed:
    - mode: '0755'
    - contents: |
        #!/bin/sh
        # Managed by Salt (netsvc.sys-dns).
        # Client qubes drop new incoming connections; sys-dns has to accept
        # the queries sys-fw sends it. iifname, not iif: iif stores eth0's
        # index, and eth0 gets a new one when sys-fw restarts (the card is
        # detached and attached again), which silently cut every qube's DNS.
        nft add rule ip qubes custom-input iifname eth0 meta l4proto { tcp, udp } th dport 53 accept
{%- if upstream == 'dnscrypt' %}
        # The upstream: DNSCrypt, through dnscrypt-proxy on 127.0.0.1:5300.
        systemd-run --unit=dnscrypt-netsvc /usr/bin/dnscrypt-proxy -config /rw/config/dnscrypt-proxy.toml
{%- endif %}
        systemctl --no-block start unbound
        # The ip -> qube map; dom0 pushes updates (netsvc.ClientMap).
        mkdir -p /run/netsvc /rw/dnslog
        /usr/libexec/netsvc-fetch-clientmap &
        # Restarted if they die: without dns-feed nothing is opened for
        # contained qubes. No start limit, so a crash loop keeps retrying.
        systemd-run --unit=dns-qube-log -p Restart=always -p RestartSec=2 -p StartLimitIntervalSec=0 /usr/libexec/dns-qube-log
        systemd-run --unit=dns-feed -p Restart=always -p RestartSec=2 -p StartLimitIntervalSec=0 /usr/libexec/dns-feed
