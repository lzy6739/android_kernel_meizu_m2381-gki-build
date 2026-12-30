#!/usr/bin/env bash
set -euo pipefail

MANIFEST="prebuilt-gki/manifest_${GKI_BUILD_ID}.xml"

manifest_revision() {
  python3 -B - "$MANIFEST" "$1" <<'PYTHON'
import re
import sys
from xml.etree import ElementTree

project, = (
    node for node in ElementTree.parse(sys.argv[1]).findall("project")
    if node.get("path") == sys.argv[2]
)
revision = project.attrib["revision"]
if not re.fullmatch(r"[0-9a-f]{40}", revision):
    raise SystemExit(f"Expected a pinned commit for {sys.argv[2]}")
print(revision)
PYTHON
}

ACK_REF="$(manifest_revision common)"
CLANG_REF="$(manifest_revision prebuilts/clang/host/linux-x86)"
RUST_REF="$(manifest_revision prebuilts/rust-toolchain/linux-x86)"

mkdir -p out-google-bakasu

# Retry the whole stream when Gitiles returns a truncated archive.
ack_stage=""
trap 'if [ -n "$ack_stage" ]; then rm -rf -- "$ack_stage"; fi' EXIT
for attempt in 1 2 3; do
  ack_stage="$(mktemp -d ./google-ack.XXXXXX)"
  if curl -fsSL "https://android.googlesource.com/kernel/common/+archive/$ACK_REF.tar.gz" \
      | tar -xz -C "$ack_stage"; then
    mv -T "$ack_stage" google-ack
    ack_stage=""
    break
  fi
  rm -rf -- "$ack_stage"
  ack_stage=""
  echo "ACK archive download or extraction failed (attempt $attempt of 3)" >&2
done

test -f google-ack/build.config.constants
bash google-ack/scripts/extract-ikconfig prebuilt-gki/Image > out-google-bakasu/.config

CLANG_VERSION="$(sed -n 's/^CLANG_VERSION="\(r[a-z0-9]*\)"$/\1/p' google-ack/build.config.constants)"
RUST_ARCHIVE="$(sed -n 's/^RUSTC_VERSION="\([0-9][a-z0-9.]*\)"$/\1/p' google-ack/build.config.constants)"
test -n "$CLANG_VERSION"
test -n "$RUST_ARCHIVE"

{
  echo "clang_ref=$CLANG_REF"
  echo "clang_version=$CLANG_VERSION"
  echo "rust_ref=$RUST_REF"
  echo "rust_archive=$RUST_ARCHIVE"
} >> "$GITHUB_OUTPUT"
