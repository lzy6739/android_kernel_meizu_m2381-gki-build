#!/usr/bin/env bash
set -euo pipefail
provider=$1
driver=$2
# PAHOLE lets a caller pick a pahole that can read compressed DWARF or BTF.
pahole=${PAHOLE:-pahole}
format=${PAHOLE_FORMAT:-dwarf}
btf_base=${BTF_BASE:-}

pahole_args=(-F "$format")
if [[ "$format" == "btf" && -n "$btf_base" ]]; then
    pahole_args+=(--btf_base "$btf_base")
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Parse each object once for both types, and run provider/driver in parallel.
"$pahole" "${pahole_args[@]}" -C cfg80211_ops,wiphy "$provider" > "$work/provider.all" &
pid_provider=$!
"$pahole" "${pahole_args[@]}" -C cfg80211_ops,wiphy "$driver" > "$work/driver.all" &
pid_driver=$!
wait "$pid_provider"
wait "$pid_driver"

extract_struct() {
    local src=$1 type=$2
    awk -v hdr="struct ${type} {" '
        $0 == hdr { in_block = 1 }
        in_block { print }
        in_block && /^}( __attribute__\(.*\))?;$/ { in_block = 0; found = 1 }
        END { if (!found) { print "error: struct not found in " FILENAME > "/dev/stderr"; exit 1 } }
    ' "$src"
}

for type in cfg80211_ops wiphy; do
    extract_struct "$work/provider.all" "$type" > "$work/provider"
    extract_struct "$work/driver.all" "$type" > "$work/driver"
    diff -u --label "cfg80211: $type" --label "Kiwi: $type" "$work/provider" "$work/driver"
done
echo "Kiwi and cfg80211 agree on struct cfg80211_ops and struct wiphy"
