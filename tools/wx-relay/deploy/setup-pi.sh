#!/usr/bin/env bash
# Sets up wx-relay as a service on Raspberry Pi OS (Bookworm, 64-bit), for
# example on a Pi 5 with a Meshtastic node on USB. Run from a checkout of the
# im4 repository, as root:
#
#   sudo tools/wx-relay/deploy/setup-pi.sh
#
# It does not start the service: edit /etc/wx-relay.json first.
set -euo pipefail

MESHTASTIC_VERSION=2.7.11 # pinned so an upgrade is a choice; latest release when this was written
VENV=/opt/wx-relay/venv
CONFIG=/etc/wx-relay.json
UNIT=/etc/systemd/system/wx-relay.service
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)

if [[ $EUID -ne 0 ]]; then
  echo "run as root: sudo $0" >&2
  exit 1
fi

# Node 22 or later.
NODE=$(command -v node || true)
if [[ -z $NODE ]] || (($("$NODE" -p 'process.versions.node.split(".")[0]') < 22)); then
  echo "wx-relay needs Node 22 or later. Raspberry Pi OS ships an older one; install it from" >&2
  echo "https://nodejs.org (linux-arm64) or NodeSource, then run this again." >&2
  exit 1
fi

# The im4 JavaScript build.
if [[ ! -f $REPO/build/im4.js ]]; then
  OWNER=$(stat -c %U "$REPO")
  if sudo -u "$OWNER" bash -lc 'command -v dart' >/dev/null; then
    echo "building build/im4.js as $OWNER"
    sudo -u "$OWNER" bash -lc "cd '$REPO' && dart pub get && bash tool/build_js.sh"
  else
    echo "build/im4.js is missing and dart is not installed. Install the Dart SDK" >&2
    echo "(https://dart.dev/get-dart, linux-arm64), run 'bash tool/build_js.sh' in $REPO, then run this again." >&2
    exit 1
  fi
fi

# The service user, with access to USB serial devices.
if ! id wxrelay >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin --groups dialout wxrelay
fi
if ! sudo -u wxrelay test -r "$REPO/tools/wx-relay/wxrelay.mjs"; then
  echo "user wxrelay cannot read $REPO; put the checkout somewhere readable, such as /opt/im4" >&2
  exit 1
fi

# The Meshtastic Python library, in its own environment.
if [[ ! -x $VENV/bin/python ]]; then
  apt-get install -y python3-venv >/dev/null
  python3 -m venv "$VENV"
fi
"$VENV/bin/pip" install --quiet "meshtastic==$MESHTASTIC_VERSION"

# Configuration, kept if it exists.
if [[ ! -f $CONFIG ]]; then
  install -m 644 "$REPO/tools/wx-relay/deploy/wx-relay.json.example" "$CONFIG"
  echo "wrote $CONFIG: edit it before starting"
fi

# The service.
sed -e "s#@NODE@#$NODE#" -e "s#@REPO@#$REPO#" "$REPO/tools/wx-relay/deploy/wx-relay.service" > "$UNIT"
systemctl daemon-reload
systemctl enable wx-relay >/dev/null
cat <<DONE
wx-relay is installed and enabled, not started.

  1. Edit $CONFIG: your county zones, the node's serial port (ls /dev/ttyACM* /dev/ttyUSB*)
     or "host" for a node on the network, the channel index, and a contact in userAgent.
  2. Try it without the radio:
       sudo -u wxrelay $NODE $REPO/tools/wx-relay/wxrelay.mjs --config $CONFIG --dry-run /tmp/wx-test --once
  3. Start it:  sudo systemctl start wx-relay
     Watch it:  journalctl -u wx-relay -f
DONE
