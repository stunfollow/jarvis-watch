#!/usr/bin/env bash
set -euo pipefail

# 构建手表 HAP。签名材料放在本机 signing.local.json（已 gitignore），
# 构建时临时注入 build-profile.json5，结束自动还原。
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLI_TOOLS="${CLI_TOOLS:-$HOME/command-line-tools}"
JAVA_HOME="${JAVA_HOME:-/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home}"

SIGN_APPLIED=0
if [[ -f "$ROOT/signing.local.json" ]]; then
  node "$ROOT/tools/signing.mjs" apply
  SIGN_APPLIED=1
fi
WEAR_APPLIED=0
if [[ -f "$ROOT/wear.local.json" ]]; then
  node "$ROOT/tools/wear.mjs" apply
  WEAR_APPLIED=1
fi
restore_local_configs() {
  if [[ "$WEAR_APPLIED" == 1 ]]; then
    node "$ROOT/tools/wear.mjs" restore
  fi
  if [[ "$SIGN_APPLIED" == 1 ]]; then
    node "$ROOT/tools/signing.mjs" restore
  fi
}
trap restore_local_configs EXIT

export JAVA_HOME
export PATH="$CLI_TOOLS/bin:$PATH"

cd "$ROOT/src"
hvigorw --no-daemon assembleHap \
  --mode module -p product=default -p module=entry@default -p buildMode=debug

HAP="entry/build/default/outputs/default/entry-default-signed.hap"
if [[ ! -f "$HAP" ]]; then
  HAP="$(ls -t entry/build/default/outputs/default/*.hap 2>/dev/null | head -1)"
fi
if [[ -z "$HAP" ]]; then
  echo "HAP 未生成" >&2
  exit 1
fi
echo "HAP: $ROOT/src/$HAP"

if [[ "${1:-}" == "install" ]]; then
  if [[ -z "${WATCH_SERIAL:-}" ]]; then
    echo "请设置 WATCH_SERIAL=<hdc 目标>" >&2
    exit 1
  fi
  hdc -t "$WATCH_SERIAL" install -r "$ROOT/src/$HAP"
fi
