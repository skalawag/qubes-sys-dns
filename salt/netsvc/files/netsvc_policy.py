"""The containment policy, in one place. Imported by dns-feed and the unbound
policy module (sys-dns) and by netsvc.Allow (sys-fw), so they can't disagree
about who is contained and which names a contained qube may use.

Two files, both kept current by Salt and dom0:
  MAP     "ip name template" for every qube behind sys-fw (netsvc.ClientMap)
  POLICY  "name pattern..." for each contained qube or disposable template
          (containment.jinja)

A pattern is "name" (that name only) or "*.name" (its subdomains, not the
name itself). A client with no line in POLICY is open. A client missing from
MAP is contained and may use no names, so a new qube fails closed until dom0
has pushed the map.
"""
import os

MAP = "/run/netsvc/clientmap"
POLICY = "/rw/config/netsvc/contained"
# sys-dns's fixed address: its prefs in create.sls, also in sys-fw.nft and
# netsvc-fw-sync. unbound listens only there, so lookups made inside sys-dns
# (netsvc-why, tests) come from it. No other qube can send from it:
# sys-fw's Qubes antispoof chain accepts a source address only from the vif
# it belongs to, and sys-dns's kernel drops arriving packets that claim its
# own address.
SYSDNS = "10.137.0.53"
# netsvc.Allow's limits, which dns-feed's table of open pairs follows: a
# pair is opened for PAIR_MIN..PAIR_MAX seconds (the answer's TTL, clamped),
# and a client holds at most MAX_PAIRS at once. A pair remembers the first
# MAX_NAMES names that opened it; both sides must cap alike, or after
# dns-feed reconnects they would disagree on which pairs to revoke.
PAIR_MIN, PAIR_MAX = 900, 86400
MAX_PAIRS = 256
MAX_NAMES = 16


class Watched:
    """A file parsed again whenever it changes."""

    def __init__(self, path, parse):
        self.path, self.parse, self.stamp, self.value = path, parse, None, {}

    def signature(self):
        try:
            st = os.stat(self.path)
        except FileNotFoundError:
            return None
        return st.st_mtime_ns, st.st_ino, st.st_size

    def get(self):
        stamp = self.signature()
        if stamp is not None and stamp != self.stamp:
            with open(self.path) as f:
                self.value = self.parse(f)
            self.stamp = stamp
        return self.value


def parse_map(f):
    return {p[0]: (p[1], p[2] if len(p) > 2 else "-")
            for p in (line.split() for line in f) if len(p) >= 2}


def parse_policy(f):
    return {p[0]: p[1:] for p in (line.split() for line in f)
            if p and not p[0].startswith("#")}


clients = Watched(MAP, parse_map)
rules = Watched(POLICY, parse_policy)


def matches(name, patterns):
    """Is name (lowercase, no final dot) covered by one of the patterns?"""
    return any(name == p or (p.startswith("*.") and name.endswith(p[1:]))
               for p in patterns)


def identify(client):
    """(name, template) for a client address, or None if it isn't in the map."""
    return clients.get().get(client)


def patterns_for(client):
    """None if the client is open, else the list of patterns it may use
    (empty: DNS only, or not in the map)."""
    if client.startswith("127.") or client == SYSDNS:
        return None  # this qube, or sys-dns (open even before the map arrives)
    who = identify(client)
    if who is None:
        return []
    name, template = who
    table = rules.get()
    return table.get(name, table.get(template))


def allowed(client, qname):
    patterns = patterns_for(client)
    return patterns is None or matches(qname, patterns)
