#!/bin/bash
# ==============================================================================
# destroy.sh — tear down the AWS <-> GCP site-to-site VPN lab
#
# Terraform owns everything the lab built on both clouds. A last check lists
# anything named aws-gcp-vpn that is still there. Deleted VPN connections and
# customer gateways stay visible in AWS for a while in the "deleted" state;
# the check ignores those.
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
./check_env.sh > /dev/null
source ./lab-common.sh

echo "NOTE: Destroying the AWS <-> GCP site-to-site VPN lab."

cd 01-vpn
terraform init
terraform destroy -auto-approve
cd ..

# ==============================================================================
# VERIFY
# ==============================================================================

echo "NOTE: Checking for anything the lab left behind."

tag='Name=tag:Name,Values=aws-gcp-vpn-*'
gf='--filter=name~^aws-gcp-vpn --format=value(name)'

left=$(
  {
    aws ec2 describe-vpcs --filters "${tag}" --query "Vpcs[].VpcId" --output text
    aws ec2 describe-instances --filters "${tag}" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
      --query "Reservations[].Instances[].InstanceId" --output text
    aws ec2 describe-vpn-connections --filters "${tag}" \
      --query "VpnConnections[?State!='deleted'].VpnConnectionId" --output text
    aws ec2 describe-customer-gateways --filters "${tag}" \
      --query "CustomerGateways[?State!='deleted'].CustomerGatewayId" --output text
    aws ec2 describe-vpn-gateways --filters "${tag}" \
      --query "VpnGateways[?State!='deleted'].VpnGatewayId" --output text
    gcloud compute instances list ${gf}
    gcloud compute vpn-tunnels list ${gf}
    gcloud compute vpn-gateways list ${gf}
    gcloud compute external-vpn-gateways list ${gf}
    gcloud compute routers list ${gf}
    gcloud compute networks list ${gf}
  } 2>/dev/null | tr '\t' '\n' | sed '/^$/d'
)

if [[ -n "${left}" ]]; then
  echo "ERROR: Still present:"
  sed 's/^/       /' <<<"${left}"
  exit 1
fi

echo "NOTE: Teardown complete."
