#!/bin/zsh
# Fetches the official Codex build for Apple chips into ./engine, which goes into the app, and checks its published hash.
set -e
cd "$(dirname "$0")"
[[ -d engine ]] && exit 0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
echo "fetching Codex"
curl -fsSL -o "$work/codex.tgz" 'https://registry.npmjs.org/@openai/codex/-/codex-0.180.0-darwin-arm64.tgz'
want='sha512-19IG8fNGmwNPqdkP9EusfDJKCP1iexr+WqpgUMSBD5fSstK25p4G+g4w43G1Mlu286PI+nFEDWyA1bjVSTxAJA=='
have="sha512-$(openssl dgst -sha512 -binary "$work/codex.tgz" | base64 | tr -d '\n')"
[[ $want == "$have" ]] || { echo "the hash of Codex is wrong, nothing was kept"; exit 1; }
tar xzf "$work/codex.tgz" -C "$work"
codex=$(find "$work/package" -type f -path '*/bin/codex' | head -1)
[[ -n $codex ]] || { echo "this package looks different than expected"; exit 1; }
# their licences go along with them
for f in LICENSE NOTICE; do curl -fsSL -o "$work/Codex-$f.txt" "https://raw.githubusercontent.com/openai/codex/rust-v0.180.0/$f"; done
curl -fsSL -o "$work/ripgrep-LICENSE.txt" https://raw.githubusercontent.com/BurntSushi/ripgrep/master/LICENSE-MIT
mv "${codex:h:h}" engine
mv "$work"/*.txt engine/
echo "Codex is in engine"
