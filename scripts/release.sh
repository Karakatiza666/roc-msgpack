#!/usr/bin/env bash
# Bundle package/ as a Roc package for a release:
#   scripts/release.sh VERSION [OUT_DIR]   (OUT_DIR default: dist/VERSION)
# Writes OUT_DIR/roc-msgpack-<hash>.tar.zst, urls.txt and SHA256SUMS. The hash is the name that
# `roc bundle` gives the archive, and Roc checks it on download. Upload the .tar.zst to the
# release VERSION; its URL is
#   https://github.com/<owner>/roc-msgpack/releases/download/VERSION/roc-msgpack-<hash>.tar.zst
# At the end, the bundle is served from 127.0.0.1 into an empty Roc cache, and a package that
# names it by that URL must pass `roc check` (Roc accepts the hash).
# ROC: the roc binary (default: roc on PATH). A release needs a clean tree (RELEASE_ALLOW_DIRTY=1
# for a local experiment only).
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(pwd)
die() { echo "release.sh: $*" >&2; exit 1; }
version=${1:-}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: scripts/release.sh MAJOR.MINOR.PATCH [OUT_DIR]"
out=${2:-dist/$version}
roc=${ROC:-$(command -v roc || true)}
[ -n "$roc" ] && [ -x "$roc" ] || die "no roc (set ROC)"
roc=$(cd "$(dirname "$roc")" && pwd)/$(basename "$roc")
if [ -n "$(git status --porcelain --untracked-files=no 2>/dev/null)" ] || [ -n "$(git status --porcelain -- package 2>/dev/null)" ]; then
  [ "${RELEASE_ALLOW_DIRTY:-}" = 1 ] || die "the tree is dirty"
  echo "release.sh: WARNING: dirty tree (RELEASE_ALLOW_DIRTY=1, never a published release)" >&2
fi
pin=$(sed -n 's/^[[:space:]]*roc: "\(nightly-[^"]*\)",$/\1/p' package/main.roc)
[ -n "$pin" ] || die "package/main.roc pins no roc nightly"
case $("$roc" version) in *"$pin"*) ;; *) die "$roc is not $pin, the pin of package/main.roc" ;; esac

work=$(mktemp -d "${TMPDIR:-/tmp}/roc-msgpack-release.XXXXXX")
serve_pid=
trap '[ -z "$serve_pid" ] || kill "$serve_pid" 2>/dev/null || true; rm -rf "$work"' EXIT
stage=$work/roc-msgpack
mkdir -p "$stage" "$work/bundle" "$work/out"
cp package/*.roc "$stage/"
cp LICENSE "$stage/LICENSE"
# The tests are not part of the bundle: tests/ is outside package/.
files=()
while IFS= read -r f; do files+=("$f"); done < <(cd "$stage" && find . -type f ! -path ./main.roc | sed 's#^\./##' | LC_ALL=C sort)
(cd "$stage" && HOME="$work/home" XDG_CACHE_HOME="$work/home/.cache" "$roc" bundle --output-dir "$work/bundle" --compression 19 main.roc "${files[@]}") >&2
got=("$work"/bundle/*.tar.zst)
[ ${#got[@]} -eq 1 ] && [ -f "${got[0]}" ] || die "roc bundle made no single archive"
file=roc-msgpack-$(basename "${got[0]}")
mv "${got[0]}" "$work/out/$file"

# The check: an empty Roc cache downloads the bundle from a local server and checks a package on it.
python3 -I -c '
import functools, http.server, os, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
with open(sys.argv[2] + ".new", "w") as f:
    f.write(str(server.server_port))
os.rename(sys.argv[2] + ".new", sys.argv[2])
server.serve_forever()
' "$work/out" "$work/port" >"$work/server.log" 2>&1 &
serve_pid=$!
for _ in $(seq 100); do [ -f "$work/port" ] && break; sleep 0.1; done
[ -f "$work/port" ] || die "the local server did not start"
mkdir -p "$work/check" "$work/check-home"
printf 'package\n\t[Use]\n\t{\n\t\tmsgpack: "http://127.0.0.1:%s/%s",\n\t}\n' "$(cat "$work/port")" "$file" >"$work/check/main.roc"
cat >"$work/check/Use.roc" <<'ROC'
import msgpack.MsgPack

Use :: [].{}

expect MsgPack.encode({ n: 5.U8 }) == [0x81, 0xA1, 0x6E, 0x05]
ROC
log=$(HOME="$work/check-home" XDG_CACHE_HOME="$work/check-home/.cache" "$roc" test --specialize=yes "$work/check/main.roc" 2>&1) || { printf '%s\n' "$log" >&2; die "roc test of a package on the bundle failed"; }
printf '%s\n' "$log" >&2
kill "$serve_pid" 2>/dev/null || true
wait "$serve_pid" 2>/dev/null || true
serve_pid=

echo "roc-msgpack $file" >"$work/out/urls.txt"
(cd "$work/out" && sha256sum "$file" urls.txt >SHA256SUMS)
mkdir -p "$(dirname "$out")"
rm -rf "$out"
mv "$work/out" "$out"
echo "$out/$file"
