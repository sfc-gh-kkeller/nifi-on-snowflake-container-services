#!/bin/bash
set -euo pipefail

FLOW_SPEC_DEFAULT="/opt/nifi/assets/nifi-flow.json"
FLOW_SPEC="${NIFI_FLOW_SPEC:-$FLOW_SPEC_DEFAULT}"

BOOTSTRAP_ENABLED="${BOOTSTRAP_NIFI_FLOW:-true}"

if [[ "${BOOTSTRAP_ENABLED,,}" != "true" ]]; then
  echo "bootstrap-flow: BOOTSTRAP_NIFI_FLOW disabled, skipping flow import"
  exit 0
fi

if [[ ! -f "${FLOW_SPEC}" ]]; then
  echo "bootstrap-flow: No flow spec found at ${FLOW_SPEC}, skipping"
  exit 0
fi

LOG_DIR="${NIFI_HOME:-/opt/nifi/nifi-current}/logs"
mkdir -p "${LOG_DIR}"
LOG_FILE="${LOG_DIR}/bootstrap-flow.log"

echo "bootstrap-flow: applying flow from ${FLOW_SPEC}" >> "${LOG_FILE}"

python3 /opt/nifi/scripts/apply-flow.py "${FLOW_SPEC}" >> "${LOG_FILE}" 2>&1


