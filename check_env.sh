#!/bin/bash
# ==============================================================================
# check_env.sh — confirm tools, AWS login and GCP login
#
# AWS: whatever the aws CLI is already using (SSO, profile or keys).
# GCP: the service account key in ./credentials.json, which Terraform's
#      google provider reads too.
# ==============================================================================

cd "$(dirname "$0")"

echo "NOTE: Validating that required commands are found in your PATH."
commands=("aws" "gcloud" "terraform" "jq")

all_found=true
for cmd in "${commands[@]}"; do
  if ! command -v "$cmd" &> /dev/null; then
    echo "ERROR: $cmd is not found in the current PATH."
    all_found=false
  else
    echo "NOTE: $cmd is found in the current PATH."
  fi
done

if [ "$all_found" = true ]; then
  echo "NOTE: All required commands are available."
else
  echo "ERROR: One or more commands are missing."
  exit 1
fi

# ------------------------------------------------------------------------------
# AWS
# ------------------------------------------------------------------------------

echo "NOTE: Checking AWS cli connection."

if ! aws sts get-caller-identity --query "Account" --output text > /dev/null; then
  echo "ERROR: Failed to connect to AWS. Please check your credentials and environment variables."
  exit 1
fi
echo "NOTE: Successfully logged into AWS."

# ------------------------------------------------------------------------------
# GCP service account login and APIs
# ------------------------------------------------------------------------------

if [[ ! -f "./credentials.json" ]]; then
  echo "ERROR: The file './credentials.json' does not exist."
  exit 1
fi

source ./lab-common.sh

echo "NOTE: Logging in to GCP with the service account in credentials.json."
if ! gcloud auth activate-service-account --key-file="./credentials.json" > /dev/null 2>&1; then
  echo "ERROR: GCP login failed. Check credentials.json."
  exit 1
fi
gcloud config set project "${PROJECT_ID}" > /dev/null 2>&1
echo "NOTE: Successfully logged into GCP project ${PROJECT_ID}."

echo "NOTE: Enabling the Compute Engine and IAP APIs."
gcloud services enable compute.googleapis.com iap.googleapis.com
