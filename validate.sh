#!/bin/bash
# ==============================================================================
# validate.sh — prove the VPN from both clouds
#
#   Tunnels   AWS's VGW telemetry for each tunnel (UP / DOWN), GCP's status
#             for each tunnel (ESTABLISHED) and each BGP session (UP).
#   Routes    what each side learned from the other over BGP.
#   Traffic   from each VM to the other VM's private IP: a ping and an HTTP
#             request, which must answer "Hello from" the other cloud.
#
# Commands run on the VMs through SSM (AWS) and SSH over IAP (GCP): neither
# VM has a public IP.
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
source ./lab-common.sh

n=$(tf_out tunnel_count)
aws_vm=$(tf_out aws_vm_id)
aws_ip=$(tf_out aws_vm_ip)
aws_vpns=$(tf_json aws_vpn_ids | jq -r '.[]')
aws_rt=$(tf_out aws_route_table_id)
gcp_vm=$(tf_out gcp_vm_name)
gcp_ip=$(tf_out gcp_vm_ip)
zone=$(tf_out gcp_zone)
region=$(tf_out gcp_region)
router=$(tf_out gcp_router)

pass=0
fail=0

row() {
  local check=$1 result=$2 ok=$3
  if [[ "${ok}" == "yes" ]]; then
    pass=$((pass + 1)); printf "%-24s %-36s %s\n" "${check}" "${result}" "PASS"
  else
    fail=$((fail + 1)); printf "%-24s %-36s %s\n" "${check}" "${result}" "FAIL"
  fi
}

echo ""
echo "============================================================"
echo "AWS <-> GCP Site-to-Site VPN Lab - Validation Output"
echo "============================================================"
echo ""
printf "NOTE: %-6s %-14s %s\n" "AWS:" "10.0.0.0/16" "VM ${aws_ip}"
printf "NOTE: %-6s %-14s %s\n" "GCP:" "172.16.0.0/16" "VM ${gcp_ip}"
echo "NOTE: ${n} tunnels, BGP on each."
echo ""
printf "%-24s %-36s %s\n" "Check" "Result" ""
printf "%-24s %-36s %s\n" "-----" "------" ""

# ------------------------------------------------------------------------------
# Tunnels and BGP, both sides
# ------------------------------------------------------------------------------

i=1
while read -r status; do
  row "AWS tunnel ${i}" "${status}" "$([[ ${status} == UP ]] && echo yes)"
  i=$((i + 1))
done < <(for v in ${aws_vpns}; do
  aws ec2 describe-vpn-connections --vpn-connection-ids "${v}" \
    --query "VpnConnections[0].VgwTelemetry[].Status" --output text | tr '\t' '\n'
done)

for t in $(tf_json gcp_tunnels | jq -r '.[]'); do
  status=$(gcloud compute vpn-tunnels describe "${t}" --region "${region}" --format 'value(status)')
  row "GCP tunnel ${t#aws-gcp-vpn-tunnel}" "${status}" "$([[ ${status} == ESTABLISHED ]] && echo yes)"
done

router_status=$(gcloud compute routers get-status "${router}" --region "${region}" --format json)

while read -r name status; do
  row "GCP BGP peer ${name#aws-gcp-vpn-peer-tunnel}" "${status}" "$([[ ${status} == UP ]] && echo yes)"
done < <(jq -r '.result.bgpPeerStatus[] | "\(.name) \(.status)"' <<<"${router_status}" | sort -V)

# ------------------------------------------------------------------------------
# Routes learned over BGP
# ------------------------------------------------------------------------------

aws_learned=$(aws ec2 describe-route-tables --route-table-ids "${aws_rt}" \
  --query "RouteTables[0].Routes[?Origin=='EnableVgwRoutePropagation'].DestinationCidrBlock" \
  --output text | tr '\t' ' ')
row "AWS learned via BGP" "${aws_learned:-nothing}" \
  "$([[ ${aws_learned} == *172.16.* ]] && echo yes)"

gcp_learned=$(jq -r '[.result.bestRoutesForRouter[]?.destRange] | unique | join(" ")' <<<"${router_status}")
row "GCP learned via BGP" "${gcp_learned:-nothing}" \
  "$([[ ${gcp_learned} == *10.0.0.0/16* ]] && echo yes)"

# ------------------------------------------------------------------------------
# Traffic, both directions
# ------------------------------------------------------------------------------
#
# probe TARGET prints two lines:
#   PING <received>/<sent> <avg ms>
#   HTTP <page text>
# ------------------------------------------------------------------------------

probe() {
  cat <<PROBE
p=\$(ping -c 3 -W 2 $1 2>&1)
rx=\$(echo "\$p" | sed -n 's/.* \([0-9]*\) received.*/\1/p')
avg=\$(echo "\$p" | sed -n 's|.*= [0-9.]*/\([0-9.]*\)/.*|\1|p')
echo "PING \${rx:-0}/3 \${avg:--}"
echo "HTTP \$(curl -s -m 5 http://$1/ || echo none)"
PROBE
}

check_traffic() {
  local label=$1 out=$2 want=$3
  local ping http rx avg
  ping=$(grep '^PING ' <<<"${out}" || true)
  http=$(grep '^HTTP ' <<<"${out}" | sed 's/^HTTP //' || true)
  rx=$(awk '{print $2}' <<<"${ping}")
  avg=$(awk '{print $3}' <<<"${ping}")

  row "${label} ping" "${rx:-0/3} replies, ${avg:--} ms" \
    "$([[ ${rx:-0} != 0/3 && -n ${rx} ]] && echo yes)"
  row "${label} HTTP" "${http:-no answer}" \
    "$([[ ${http} == "${want}" ]] && echo yes)"
}

aws_out=$(aws_run "${aws_vm}" "$(probe "${gcp_ip}")" || true)
check_traffic "AWS -> GCP" "${aws_out}" "Hello from GCP"

gcp_out=$(gcp_run "${gcp_vm}" "${zone}" "$(probe "${aws_ip}")" || true)
check_traffic "GCP -> AWS" "${gcp_out}" "Hello from AWS"

echo ""
if [[ ${fail} -eq 0 ]]; then
  echo "NOTE: All ${pass} checks passed."
else
  echo "ERROR: ${fail} of $((pass + fail)) checks failed."
  exit 1
fi
