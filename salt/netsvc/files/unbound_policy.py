"""unbound Python module (sys-dns): a contained qube is answered only for the
names on its list. Any other lookup gets REFUSED, so nothing it sends can be
carried out to a name server it controls. Open qubes are unaffected.

Loaded by /rw/config/unbound.d/policy.conf (netsvc.sys-dns). The decision is
netsvc_policy.allowed(), the same function dns-feed uses. Anything that goes
wrong refuses the query; a script that doesn't load stops unbound starting.

Queries unbound makes for itself (name servers, DNSSEC keys) have no client,
and pass. Answers unbound already holds in its cache are given without
reaching this module: a contained qube may get an answer for a name some
other qube looked up recently, but nothing is sent out for it.
"""
import sys

sys.path.insert(0, "/usr/lib/netsvc")
import netsvc_policy  # noqa: E402


def init_standard(id, env):
    log_info("netsvc policy module loaded")
    return True


def deinit(id):
    return True


def inform_super(id, qstate, superqstate, qdata):
    return True


def operate(id, event, qstate, qdata):
    if event == MODULE_EVENT_NEW:
        try:
            replies = qstate.mesh_info.reply_list
            if replies:  # a client's query (not one unbound makes itself)
                client = replies.query_reply.addr
                name = qstate.qinfo.qname_str.rstrip(".").lower()
                if not netsvc_policy.allowed(client, name):
                    qstate.return_rcode = RCODE_REFUSED
                    qstate.ext_state[id] = MODULE_FINISHED
                    return True
        except Exception as e:
            log_err("netsvc policy: %r" % (e,))
            qstate.return_rcode = RCODE_REFUSED
            qstate.ext_state[id] = MODULE_FINISHED
            return True
        qstate.ext_state[id] = MODULE_WAIT_MODULE
        return True
    if event == MODULE_EVENT_PASS:
        qstate.ext_state[id] = MODULE_WAIT_MODULE
        return True
    if event == MODULE_EVENT_MODDONE:
        qstate.ext_state[id] = MODULE_FINISHED
        return True
    log_err("netsvc policy: unexpected event %d" % event)
    qstate.ext_state[id] = MODULE_ERROR
    return True
