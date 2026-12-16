#!/usr/bin/env bash
set -euo pipefail

# Surface the failed stage and Swift/XCTest diagnostics in the Actions summary.
log=$(mktemp)
trap 'rm -f "$log"' EXIT
bash scripts/build-dmg.sh 2>&1 | tee "$log" || {
    status=$?
    awk '
        /^==>/ { stage=$0; n=0 }
        /[Ee]rror:|[Ff]atal error|failed:|[Cc]rash|[Aa]ssertion failed/ && n<8 { errors[++n]=$0 }
        NF { last=$0 }
        function annotate(text) {
            gsub(/%/, "%25", text); gsub(/\r/, "%0D", text)
            print "::error::" stage " | " substr(text, 1, 1500)
        }
        END {
            if (!n) annotate(last)
            for (i=1; i<=n; i++) annotate(errors[i])
        }
    ' "$log"
    exit "$status"
}
