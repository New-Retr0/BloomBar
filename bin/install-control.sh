#!/bin/zsh
# Installs the menu-bar controller's LaunchAgent (rendered from a template for this
# user and checkout). Provider and watchdog jobs are never touched.
set -euo pipefail

ROOT="${0:A:h:h}"
UID_VALUE=$(/usr/bin/id -u)
DOMAIN="gui/${UID_VALUE}"
LABEL="io.darkbloom.control"
TEMPLATE="${ROOT}/launchagents/${LABEL}.plist.template"
USER_AGENT_DIR="${HOME}/Library/LaunchAgents"
USER_PLIST="${USER_AGENT_DIR}/${LABEL}.plist"

/bin/mkdir -p "${USER_AGENT_DIR}" "${HOME}/Library/Logs/Darkbloom"
/usr/bin/sed -e "s#__ROOT__#${ROOT}#g" -e "s#__HOME__#${HOME}#g" "${TEMPLATE}" > "${USER_PLIST}.tmp"
/usr/bin/plutil -lint "${USER_PLIST}.tmp" >/dev/null
/bin/chmod 600 "${USER_PLIST}.tmp"
/bin/mv -f "${USER_PLIST}.tmp" "${USER_PLIST}"

/bin/launchctl bootout "${DOMAIN}/${LABEL}" >/dev/null 2>&1 || true
/bin/launchctl bootstrap "${DOMAIN}" "${USER_PLIST}"
/bin/launchctl kickstart -k "${DOMAIN}/${LABEL}"
/usr/bin/printf '%s\n' "Installed ${LABEL}; provider/watchdog jobs were unchanged."
