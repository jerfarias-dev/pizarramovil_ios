#!/usr/bin/env bash
# Conformance iOS: ref-server limpio + swift test (WS_REF) + self-conformance del server.
set -e
pkill -f 'ref-server.mjs' 2>/dev/null || true; cd "$(dirname "$0")"
node contract/tools/ref-server/ref-server.mjs 9001 >/tmp/qa_refsrv.log 2>&1 & SRV=$!
trap 'kill $SRV 2>/dev/null' EXIT; sleep 1
WS_REF=1 swift test --package-path Packages/PizarraKit 2>&1 | grep -E "Executed .* tests" | tail -1
sleep 2; kill $SRV; node contract/tools/ref-server/ref-server.mjs 9001 >/dev/null 2>&1 & SRV=$!
sleep 1; node contract/tools/ref-server/conformance.test.mjs
