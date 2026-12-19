#!/bin/sh
# Lint the repository: shellcheck over every shell script, salt-lint over
# every state (settings in .salt-lint). Prints nothing and exits 0 when
# clean. Run it from anywhere in the repository.
set -eu
cd "$(git rev-parse --show-toplevel)"
rc=0
# Scripts are found by a shebang line, so ones without .sh count too.
scripts=$(grep -lE '^#!/(usr/)?bin/(env )?(ba)?sh' -r salt lint.sh)
# shellcheck disable=SC2086 # one word per file
shellcheck -S warning $scripts || rc=1
# salt-lint reads a state from stdin when it isn't a terminal, so: none.
# shellcheck disable=SC2046 # one word per file
salt-lint $(find salt -name '*.sls' | sort) </dev/null || rc=1
exit $rc
