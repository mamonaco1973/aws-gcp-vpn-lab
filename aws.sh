#!/bin/bash
# ==============================================================================
# aws.sh — curl the GCP VM from the AWS VM, across the VPN
#
# The command runs on the AWS VM through SSM Run Command (the VM has no
# public IP). The answer comes from the GCP VM's private IP.
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
source ./lab-common.sh

aws_ip=$(tf_out aws_vm_ip)
gcp_ip=$(tf_out gcp_vm_ip)

echo "NOTE: AWS EC2 instance is ${aws_ip}."
echo "NOTE: GCP VM instance is ${gcp_ip}."
echo "NOTE: On the AWS EC2 instance: curl http://${gcp_ip}/"
echo ""

aws_run "$(tf_out aws_vm_id)" "curl -s -m 5 http://${gcp_ip}/ || echo 'ERROR: no answer from ${gcp_ip}'" |
  sed '/^$/d'
