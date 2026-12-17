# ==============================================================================
# lab-common.sh — helpers sourced by the lab's scripts
#
# Both VMs are private with no internet path, so commands reach them through
# each cloud's own access path:
#
#   aws_run   SSM Run Command (AWS-RunShellScript) through the VPC endpoints
#   gcp_run   SSH through IAP's TCP forwarding, with the key Terraform made
#
# Each prints the command's standard output only.
# ==============================================================================

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PROJECT_ID="$(jq -r '.project_id' "${LAB_DIR}/credentials.json" 2>/dev/null || true)"
export CLOUDSDK_CORE_PROJECT="${PROJECT_ID}"

tf_out() { terraform -chdir="${LAB_DIR}/01-vpn" output -raw "$1"; }
tf_json() { terraform -chdir="${LAB_DIR}/01-vpn" output -json "$1"; }

# aws_run INSTANCE_ID SCRIPT
aws_run() {
  local id=$1 script=$2 cmd status
  cmd=$(aws ssm send-command --instance-ids "${id}" \
    --document-name AWS-RunShellScript \
    --parameters "$(jq -n --arg s "${script}" '{commands: [$s]}')" \
    --query "Command.CommandId" --output text) || return 1

  for _ in $(seq 1 60); do
    status=$(aws ssm get-command-invocation --command-id "${cmd}" --instance-id "${id}" \
      --query "Status" --output text 2>/dev/null || echo Pending)
    case "${status}" in
      Success|Failed) break ;;
      Cancelled|TimedOut) return 1 ;;
    esac
    sleep 2
  done

  aws ssm get-command-invocation --command-id "${cmd}" --instance-id "${id}" \
    --query "StandardOutputContent" --output text
}

# gcp_run VM ZONE SCRIPT
gcp_run() {
  local vm=$1 zone=$2 script=$3 err rc=0
  # stderr goes to a file: gcloud prints IAP tunnel notices there.
  err=$(mktemp)
  gcloud compute ssh "vpnlab@${vm}" --zone "${zone}" --tunnel-through-iap \
    --ssh-key-file "${LAB_DIR}/01-vpn/aws-gcp-vpn-key.pem" \
    --strict-host-key-checking=no --quiet --command "${script}" \
    -- -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR 2>"${err}" || rc=$?
  [[ ${rc} -ne 0 ]] && cat "${err}" >&2
  rm -f "${err}"
  return ${rc}
}
