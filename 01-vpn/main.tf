# ==============================================================================
# AWS <-> GCP SITE-TO-SITE VPN LAB
# ==============================================================================
#
# One AWS VPC and one GCP VPC joined by IPsec tunnels with BGP, with no
# on-premises gear in between: each cloud's managed VPN gateway is the other
# one's "customer" device.
#
#   AWS 10.0.0.0/16    VPC, virtual private gateway, two customer gateways,
#                      two site-to-site VPN connections, two tunnels each
#   GCP 172.16.0.0/16  VPC, HA VPN gateway (two public IPs), external VPN
#                      gateway (AWS's four tunnel IPs), Cloud Router, tunnels
#
# GCP's HA VPN only does dynamic routing, so every tunnel carries a BGP
# session between AWS's virtual private gateway and the Cloud Router. Each
# side learns the other's address space from BGP: no static routes.
#
# Four tunnels, Google's documented layout for AWS, which carries the HA VPN
# 99.99% SLA: one AWS VPN connection to each of the HA VPN gateway's two
# interfaces, two tunnels each.
#
# Each side has one small Ubuntu 26.04 VM with no public IP and no internet
# path. It serves "Hello from <cloud>" on port 80 (python3, already on the
# image, so nothing is installed). AWS's VM is reached with SSM through VPC
# endpoints, GCP's with SSH through IAP.
# ==============================================================================

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    tls = {
      source = "hashicorp/tls"
    }
    local = {
      source = "hashicorp/local"
    }
  }
}

locals {
  credentials = jsondecode(file("${path.module}/../credentials.json"))
}

provider "aws" {
  region = var.aws_region
}

provider "google" {
  project     = local.credentials.project_id
  credentials = file("${path.module}/../credentials.json")
  region      = var.gcp_region
}

# ------------------------------------------------------------------------------
# Variables
# ------------------------------------------------------------------------------

variable "aws_region" {
  description = "AWS region for the VPC and VPN."
  type        = string
  default     = "us-east-1"
}

variable "gcp_region" {
  description = "GCP region for the subnet, HA VPN gateway and Cloud Router."
  type        = string
  default     = "us-east4"
}

variable "gcp_zone" {
  description = "GCP zone for the VM."
  type        = string
  default     = "us-east4-a"
}

variable "aws_cidr" {
  description = "AWS VPC address space."
  type        = string
  default     = "10.0.0.0/16"
}

variable "aws_vm_subnet" {
  description = "AWS subnet for the VM and the SSM endpoints."
  type        = string
  default     = "10.0.1.0/24"
}

variable "gcp_cidr" {
  description = "GCP address space, advertised to AWS over BGP."
  type        = string
  default     = "172.16.0.0/16"
}

variable "gcp_vm_subnet" {
  description = "GCP subnet for the VM."
  type        = string
  default     = "172.16.1.0/24"
}

variable "aws_asn" {
  description = "BGP ASN of AWS's virtual private gateway."
  type        = number
  default     = 64512
}

variable "gcp_asn" {
  description = "BGP ASN of the GCP Cloud Router."
  type        = number
  default     = 64514
}

variable "aws_instance_type" {
  description = "AWS VM size."
  type        = string
  default     = "t3.micro"
}

variable "gcp_machine_type" {
  description = "GCP VM size."
  type        = string
  default     = "e2-small"
}
