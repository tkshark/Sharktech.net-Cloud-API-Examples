#!/bin/bash

set -euo pipefail

############################################################################################################################
# Find every router that has an interface IP on one of the subnet UUIDs listed in TARGET_SUBNET_IDS
# or is attached to one of the network UUIDs listed in TARGET_NETWORK_IDS.
# Output is written as JSON so it can be consumed by createMetrics.sh.
############################################################################################################################

############################################# Connection Settings ###########################################################
project="${OS_PROJECT_NAME:-}"
domainID="${OS_USER_DOMAIN_NAME:-Default}"
serverHost="${OS_SERVER_HOST:-scp-lax.sharktech.net}"
username="${OS_USERNAME:-}"
userSecret="${OS_PASSWORD:-}"
authUrl="${OS_AUTH_URL:-https://${serverHost}:5000/v3}"

############################################# Router Search Settings ########################################################
TARGET_SUBNET_IDS=(
  # "11111111-1111-1111-1111-111111111111"
  # "22222222-2222-2222-2222-222222222222"
)

TARGET_NETWORK_IDS=(
  # "33333333-3333-3333-3333-333333333333"
)

OUTPUT_FILE="${OUTPUT_FILE:-router-meter-input.json}"

require_command() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Missing required command: $1" >&2
    exit 1
  }
}

trim_trailing_slash() {
  local value="$1"
  printf '%s\n' "${value%/}"
}

discover_endpoint() {
  local service_type="$1"
  jq -r --arg service_type "$service_type" '
    .token.catalog[]
    | select(.type == $service_type)
    | .endpoints[]
    | select(.interface == "public")
    | .url
  ' <<<"$AUTH_RESPONSE_BODY" | head -n 1
}

api_get() {
  local url="$1"
  curl -ksS --fail -H 'Content-Type: application/json' -H "X-Auth-Token: ${AUTH_TOKEN}" "$url"
}

array_to_json() {
  if [ "$#" -eq 0 ]; then
    printf '[]\n'
  else
    printf '%s\n' "$@" | jq -R . | jq -s .
  fi
}

require_command curl
require_command jq

if [ -z "$project" ] || [ -z "$username" ] || [ -z "$userSecret" ]; then
  echo "Set OS_PROJECT_NAME, OS_USERNAME, and OS_PASSWORD before running." >&2
  exit 1
fi

if [ "${#TARGET_SUBNET_IDS[@]}" -eq 0 ] && [ "${#TARGET_NETWORK_IDS[@]}" -eq 0 ]; then
  echo "Populate TARGET_SUBNET_IDS and/or TARGET_NETWORK_IDS before running." >&2
  exit 1
fi

auth_headers_file="$(mktemp)"
auth_body_file="$(mktemp)"
trap 'rm -f "$auth_headers_file" "$auth_body_file"' EXIT

curl -ksS --fail -D "$auth_headers_file" -o "$auth_body_file" \
  -H 'Content-Type: application/json' \
  -d @- \
  "${authUrl}/auth/tokens" <<JSON
{
  "auth": {
    "identity": {
      "methods": [
        "password"
      ],
      "password": {
        "user": {
          "name": "${username}",
          "domain": {
            "name": "${domainID}"
          },
          "password": "${userSecret}"
        }
      }
    },
    "scope": {
      "project": {
        "name": "${project}",
        "domain": {
          "name": "${domainID}"
        }
      }
    }
  }
}
JSON

AUTH_TOKEN="$(awk 'BEGIN{IGNORECASE=1} /^X-Subject-Token:/ {gsub(/\r/, "", $2); print $2}' "$auth_headers_file")"
AUTH_RESPONSE_BODY="$(cat "$auth_body_file")"

if [ -z "$AUTH_TOKEN" ]; then
  echo "Authentication failed: no X-Subject-Token returned." >&2
  exit 1
fi

NETWORK_URL="$(trim_trailing_slash "$(discover_endpoint network)")"
if [ -z "$NETWORK_URL" ]; then
  echo "Could not discover the OpenStack network endpoint from the service catalog." >&2
  exit 1
fi

case "$NETWORK_URL" in
  */v2.0) NEUTRON_BASE="$NETWORK_URL" ;;
  *) NEUTRON_BASE="${NETWORK_URL}/v2.0" ;;
esac

echo "Using network endpoint: ${NEUTRON_BASE}"
echo "Searching for routers with interfaces on the configured subnet/network UUIDs..."

ports_json="$(api_get "${NEUTRON_BASE}/ports?limit=10000")"
routers_json="$(api_get "${NEUTRON_BASE}/routers?limit=10000")"
subnets_json="$(api_get "${NEUTRON_BASE}/subnets?limit=10000")"
target_subnets_json="$(array_to_json "${TARGET_SUBNET_IDS[@]}")"
target_networks_json="$(array_to_json "${TARGET_NETWORK_IDS[@]}")"

jq -n \
  --argjson ports "$ports_json" \
  --argjson routers "$routers_json" \
  --argjson subnets "$subnets_json" \
  --argjson target_subnets "$target_subnets_json" \
  --argjson target_networks "$target_networks_json" '
  def router_port:
    (.device_owner == "network:router_interface"
     or .device_owner == "network:router_interface_distributed"
     or .device_owner == "network:ha_router_replicated_interface");

  def ports_for_router($router_id):
    $ports.ports
    | map(select(router_port and .device_id == $router_id));

  [
    $routers.routers[]
    | . as $router
    | (ports_for_router($router.id)) as $router_ports
    | (
        $router_ports
        | map(
            select(
              (($target_networks | index(.network_id)) != null)
              or any(.fixed_ips[]?; (.subnet_id as $subnet_id | ($target_subnets | index($subnet_id)) != null))
            )
          )
      ) as $matched_ports
    | ($router_ports | map(.fixed_ips[]?)) as $fixed_ips
    | ($matched_ports | map(.fixed_ips[]?)) as $matched_fixed_ips
    | select(($matched_ports | length) > 0)
    | {
        router_id: $router.id,
        router_name: ($router.name // ""),
        project_id: ($router.project_id // $router.tenant_id // ""),
        matched_network_ids: ($matched_ports | map(.network_id) | unique),
        matched_ips: ($matched_fixed_ips | map(.ip_address) | unique),
        matched_subnet_ids: ($matched_fixed_ips | map(.subnet_id) | unique),
        internal_subnets: (
          $fixed_ips
          | map(.subnet_id)
          | unique
          | map(
              . as $subnet_id
              | ($subnets.subnets[] | select(.id == $subnet_id))
              | {
                  subnet_id: .id,
                  subnet_name: (.name // ""),
                  cidr: .cidr
                }
            )
        )
      }
  ]
' | tee "$OUTPUT_FILE"

echo
echo "Saved router meter input to ${OUTPUT_FILE}"
echo "Summary:"
jq -r '
  if length == 0 then
    "No routers matched the configured subnet/network UUID list."
  else
    .[]
    | "router_id=\(.router_id) router_name=\(.router_name // "") project_id=\(.project_id) matched_network_ids=\(.matched_network_ids | join(",")) matched_ips=\(.matched_ips | join(","))"
  end
' "$OUTPUT_FILE"
