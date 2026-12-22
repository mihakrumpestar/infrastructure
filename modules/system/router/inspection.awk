# Compile reviewed, single-line signatures. Suricata -T checks the full grammar.
function fail(message) {
    print FILENAME ":" FNR ": " message > "/dev/stderr"
    failed = 1
    exit 1
}

BEGIN {
    RS = "\r\n|\r|\n"
    split(approved, ids)
    for (i in ids) {
        if (ids[i] in block) fail("Duplicate inspectSids")
        block[ids[i]] = 1
    }
}

{
    if (!/^.*$/) fail("invalid UTF-8")
    gsub(/^\s+|\s+$/, "")
    if ($0 == "" || /^#/) next
    if (/\0/ || !match($0, /^(alert|drop)([ \t]+.+\(.+\))$/, rule))
        fail("expected one complete alert or drop signature")

    # Even quoted SID text must not make a promotion ambiguous.
    options = tolower($0)
    if (!match(options, /[(;]\s*sid\s*:\s*([1-9][0-9]*)\s*;/, id) ||
        split(options, parts, /\<sid\s*:/) != 2)
        fail("expected one unambiguous positive SID")
    sid = id[1]
    if (sid in seen) fail("duplicate SID " sid)
    seen[sid] = 1

    if (options ~ /[(;]\s*(nfq_set_mark|replace|bypass|requires|gid|lua|luajit)\>/)
        fail("disallowed inline rule option")
    if (rule[1] == "drop" && !(sid in block)) fail("unapproved drop SID " sid)
    print ((sid in block) ? "drop" : "alert") rule[2]
}

END {
    if (failed) exit 1
    if (!length(seen)) fail("No active router inspection signatures")
    for (sid in block)
        if (!(sid in seen)) fail("Approved SID absent from rulesFile: " sid)
}
