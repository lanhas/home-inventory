#!/bin/zsh
# Finder starts a new shell. Resolve symlinks (including the Desktop shortcut)
# and use the user's installed tools without changing global Xcode settings.
set -eu
cd "${0:A:h:h:h}"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if [[ -d /Applications/Xcode.app/Contents/Developer && -z ${DEVELOPER_DIR:-} ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
tools="$HOME/Developer/jiayou-tools"
if [[ -x "$tools/flutter/bin/flutter" ]]; then
  export FLUTTER_ROOT="$tools/flutter" PUB_CACHE="$tools/pub-cache"
  export PATH="$FLUTTER_ROOT/bin:$PATH"
fi
if ! node -e 'process.exit(Number(!process.features.typescript))' 2>/dev/null; then
  candidates=("${NVM_DIR:-$HOME/.nvm}"/versions/node/v*/bin/node(NnOn))
  for candidate in "${candidates[@]}"; do
    if "$candidate" -e 'process.exit(Number(!process.features.typescript))' 2>/dev/null; then
      export PATH="${candidate:h}:$PATH"
      break
    fi
  done
fi
if ! node -e 'process.exit(Number(!process.features.typescript))' 2>/dev/null; then
  echo '未找到支持 TypeScript 的 Node.js，请先准备 Node.js 22.18 或更高版本。'
  exit 2
fi
export FLUTTER_SUPPRESS_ANALYTICS=true DART_SUPPRESS_ANALYTICS=true COCOAPODS_DISABLE_STATS=true
export GH_PROMPT_DISABLED=1 GIT_TERMINAL_PROMPT=0 npm_config_prefer_offline=true
exec node --experimental-strip-types scripts/iphone_update.ts "${@}"
