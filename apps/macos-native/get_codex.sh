#!/bin/zsh
# Fetches the official Codex build for Apple chips into this folder only and checks its published hash.
set -e
mkdir -p ~/OnyxMac/codex-download && cd ~/OnyxMac/codex-download
curl -fsSL -o codex.tgz 'https://registry.npmjs.org/@openai/codex/-/codex-0.180.0-darwin-arm64.tgz'
want='sha512-19IG8fNGmwNPqdkP9EusfDJKCP1iexr+WqpgUMSBD5fSstK25p4G+g4w43G1Mlu286PI+nFEDWyA1bjVSTxAJA=='
have="sha512-$(openssl dgst -sha512 -binary codex.tgz | base64 | tr -d '\n')"
[ "$want" = "$have" ] || { echo HASH MISMATCH; rm codex.tgz; exit 1; }
echo HASH OK
tar tzf codex.tgz
tar xzf codex.tgz
rm codex.tgz
find package -type f -perm +111 -exec ls -l {} ';'