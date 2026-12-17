#!/bin/bash
# ==============================================================================
# gcp.sh — curl the AWS VM from the GCP VM, across the VPN
#
# The command runs on the GCP VM over SSH through IAP (the VM has no public
# IP). The answer comes from the AWS VM's private IP.
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
source ./lab-common.sh

aws_ip=$(tf_out aws_vm_ip)
gcp_ip=$(tf_out gcp_vm_ip)

echo "NOTE: AWS EC2 instance is ${aws_ip}."
echo "NOTE: GCP VM instance is ${gcp_ip}."
echo "NOTE: On the GCP VM instance: curl http://${aws_ip}/"
echo ""

gcp_run "$(tf_out gcp_vm_name)" "$(tf_out gcp_zone)" \
  "curl -s -m 5 http://${aws_ip}/ || echo 'ERROR: no answer from ${aws_ip}'" |
  sed '/^$/d'
