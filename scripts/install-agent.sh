#!/bin/bash
set -euo pipefail

bin_dir="${AGENT_BIN_DIR:-$HOME/bin}"
identity="${SIGN_IDENTITY:-kbdcmd-dev}"
if [[ "$identity" == "kbdcmd-dev" ]] && ! /usr/bin/security find-identity -v -p codesigning | grep -F '"kbdcmd-dev"' >/dev/null; then
  identity="-"
fi
if [[ "$identity" == "-" ]]; then
  if [[ "${KBDCMD_REQUIRE_CERT:-0}" == "1" ]]; then
    echo "Missing signing identity. Run make signing-cert or provide SIGN_IDENTITY." >&2
    exit 1
  fi
  echo "Using ad hoc signing. Rebuilding can require a fresh Accessibility grant." >&2
fi

mkdir -p "$bin_dir"
staged=$(mktemp "$bin_dir/.kbdcmd-agent.XXXXXXXX")
trap 'rm -f "$staged"' EXIT
install -m 755 .build/debug/kbdcmd-agent "$staged"
/usr/bin/codesign --force --sign "$identity" --identifier org.libred.kbdcmd.agent \
  --options runtime --timestamp=none "$staged"
/usr/bin/codesign --verify --strict "$staged"

# Install a snapshot of the same data the development executable reads. The
# installed agent must work outside the checkout and ignore the caller's cwd.
data_dir="$bin_dir/kbdcmd-agent-data"
mkdir -p "$data_dir"/{prompts,fixtures,scenarios}
install -m 644 AgentDevelopment/prompts/{planner,page,next-step,task-plan,intent,controls,goal,section,rewrite}.txt "$data_dir/prompts/"
install -m 644 AgentDevelopment/fixtures/*.json "$data_dir/fixtures/"
install -m 644 AgentDevelopment/scenarios/{tasks,universal,planning,language,variations,outcomes,voice,voice-variations,daily,shortcuts,conversation,telegram}.json "$data_dir/scenarios/"
mv -f "$staged" "$bin_dir/kbdcmd-agent"
echo "Installed $bin_dir/kbdcmd-agent"
