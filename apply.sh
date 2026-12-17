#!/bin/bash
# ==============================================================================
# apply.sh — build the AWS <-> GCP site-to-site VPN lab
#
# 01-vpn: AWS VPC + VM + virtual private gateway + VPN connection(s),
#         GCP VPC + VM + HA VPN gateway + Cloud Router + tunnels + BGP peers.
#
# Then waits for both VMs to serve their page and every tunnel and BGP
# session to come up, and runs validate.sh.
#
# The tunnel count is Terraform's tunnel_count (2 or 4, default 2):
#
#   TF_VAR_tunnel_count=4 ./apply.sh
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
./check_env.sh
source ./lab-common.sh

# ==============================================================================
# BUILD
# ==============================================================================

echo "NOTE: Building both networks, both VMs and the VPN."

cd 01-vpn
terraform init
terraform apply -auto-approve
cd ..

n=$(tf_out tunnel_count)
aws_vm=$(tf_out aws_vm_id)
aws_vpns=$(tf_json aws_vpn_ids | jq -r '.[]')
gcp_vm=$(tf_out gcp_vm_name)
zone=$(tf_out gcp_zone)
region=$(tf_out gcp_region)
router=$(tf_out gcp_router)
tunnels=$(tf_json gcp_tunnels | jq -r '.[]')

# ==============================================================================
# WAIT FOR THE VMS
# ==============================================================================
#
# Each VM's startup script writes /opt/aws-gcp-vpn/ready once the page is up.
# The AWS VM first has to register with SSM through the VPC endpoints.
# ==============================================================================

echo "NOTE: Waiting for the AWS VM to register with SSM."

for i in $(seq 1 40); do
  online=$(aws ssm describe-instance-information \
    --filters "Key=InstanceIds,Values=${aws_vm}" \
    --query "InstanceInformationList[0].PingStatus" --output text 2>/dev/null || true)
  if [[ "${online}" == "Online" ]]; then
    break
  fi
  if [[ $i -eq 40 ]]; then
    echo "ERROR: AWS VM did not register with SSM after 10 minutes."
    exit 1
  fi
  sleep 15
done

ready='test -f /opt/aws-gcp-vpn/ready && echo READY || echo WAITING'

for i in $(seq 1 30); do
  if [[ "$(aws_run "${aws_vm}" "${ready}" || true)" == READY* ]]; then
    echo "NOTE: AWS VM is serving its page."
    break
  fi
  if [[ $i -eq 30 ]]; then
    echo "ERROR: AWS VM page not ready after about 5 minutes."
    exit 1
  fi
  sleep 10
done

echo "NOTE: Waiting for the GCP VM to serve its page."

for i in $(seq 1 30); do
  if [[ "$(gcp_run "${gcp_vm}" "${zone}" "${ready}" 2>/dev/null || true)" == READY* ]]; then
    echo "NOTE: GCP VM is serving its page."
    break
  fi
  if [[ $i -eq 30 ]]; then
    echo "ERROR: GCP VM page not ready after about 5 minutes."
    exit 1
  fi
  sleep 10
done

# ==============================================================================
# WAIT FOR THE TUNNELS AND BGP
# ==============================================================================
#
# AWS reports each tunnel UP or DOWN in its VGW telemetry, which turns UP
# only once BGP is up over it. GCP reports each tunnel ESTABLISHED and each
# Cloud Router BGP peer UP.
# ==============================================================================

echo "NOTE: Waiting for all ${n} tunnels and BGP sessions on both sides."

for i in $(seq 1 60); do
  aws_up=$(aws ec2 describe-vpn-connections --vpn-connection-ids ${aws_vpns} \
    --query "length(VpnConnections[].VgwTelemetry[?Status=='UP'][])" --output text)
  gcp_up=0
  for t in ${tunnels}; do
    s=$(gcloud compute vpn-tunnels describe "${t}" --region "${region}" --format 'value(status)' 2>/dev/null || true)
    [[ "${s}" == "ESTABLISHED" ]] && gcp_up=$((gcp_up + 1))
  done
  bgp_up=$(gcloud compute routers get-status "${router}" --region "${region}" --format json 2>/dev/null |
    jq '[.result.bgpPeerStatus[]? | select(.status == "UP")] | length' || echo 0)

  echo "NOTE: AWS tunnels up: ${aws_up}/${n}, GCP tunnels up: ${gcp_up}/${n}, BGP sessions up: ${bgp_up}/${n}."
  if [[ "${aws_up}" == "${n}" && "${gcp_up}" == "${n}" && "${bgp_up}" == "${n}" ]]; then
    break
  fi
  if [[ $i -eq 60 ]]; then
    echo "ERROR: Tunnels not up after 15 minutes."
    exit 1
  fi
  sleep 15
done

# ==============================================================================
# VALIDATE
# ==============================================================================

./validate.sh
