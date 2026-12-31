#!/bin/sh
# A table (CSV, TSV) shown beside its text and edited on, with the
# pointer and the keyboard (tests/inferno/xenith_table_test.sh, run
# inside a headless Xenith).
. "$(dirname "$0")/common.sh"
. "$(dirname "$0")/xenith_inside.sh"
cd "$ROOT"
XENITH_INSIDE_TIMEOUT=${XENITH_INSIDE_TIMEOUT:-120} \
xenith_inside xenith_table /tests/inferno/xenith_table_test.sh
