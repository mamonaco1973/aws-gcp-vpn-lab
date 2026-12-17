# ==============================================================================
# VPN: BOTH SIDES
# ==============================================================================
#
# Build order, which Terraform works out from the references:
#
#   GCP HA VPN gateway (two public IPs)
#     --> AWS customer gateway per GCP interface used
#     --> AWS VPN connection per customer gateway (two tunnels each)
#     --> GCP external VPN gateway (AWS's tunnel outside IPs)
#     --> GCP tunnels, Cloud Router interfaces and BGP peers
#
# Every tunnel gets a fixed /30 inside range from 169.254.10.0/24, set on
# AWS's side, so the BGP addresses are the same on every build:
#
#   tunnel1 169.254.10.0/30   tunnel2 169.254.10.4/30
#   tunnel3 169.254.10.8/30   tunnel4 169.254.10.12/30
#
# AWS takes the first host of each /30, GCP the second.
# ==============================================================================

locals {
  # One AWS VPN connection per GCP interface used: 1 for 2 tunnels, 2 for 4.
  connection_count = var.tunnel_count / 2

  # tunnelN -> which AWS connection and which of its two tunnels, which GCP
  # interface it ends on, and which external gateway interface it is.
  tunnels = merge([
    for c in range(local.connection_count) : {
      for t in [1, 2] : "tunnel${c * 2 + t}" => {
        connection  = c
        aws_tunnel  = t
        gcp_iface   = c
        peer_iface  = c * 2 + t - 1
        inside_cidr = cidrsubnet("169.254.10.0/24", 6, c * 2 + t - 1)
      }
    }
  ]...)

  # The AWS-side facts each GCP tunnel needs, picked by tunnel number.
  aws_tunnel_facts = {
    for k, v in local.tunnels : k => {
      outside_ip = v.aws_tunnel == 1 ? aws_vpn_connection.gcp[v.connection].tunnel1_address : aws_vpn_connection.gcp[v.connection].tunnel2_address
      psk        = v.aws_tunnel == 1 ? aws_vpn_connection.gcp[v.connection].tunnel1_preshared_key : aws_vpn_connection.gcp[v.connection].tunnel2_preshared_key
      aws_bgp_ip = v.aws_tunnel == 1 ? aws_vpn_connection.gcp[v.connection].tunnel1_vgw_inside_address : aws_vpn_connection.gcp[v.connection].tunnel2_vgw_inside_address
      gcp_bgp_ip = v.aws_tunnel == 1 ? aws_vpn_connection.gcp[v.connection].tunnel1_cgw_inside_address : aws_vpn_connection.gcp[v.connection].tunnel2_cgw_inside_address
    }
  }
}

# ==============================================================================
# GCP HA VPN GATEWAY AND CLOUD ROUTER
# ==============================================================================

resource "google_compute_ha_vpn_gateway" "gw" {
  name    = "aws-gcp-vpn-gw"
  region  = var.gcp_region
  network = google_compute_network.lab.id
}

# DEFAULT advertise mode: the router advertises every subnet in the VPC,
# here 172.16.1.0/24.
resource "google_compute_router" "router" {
  name    = "aws-gcp-vpn-router"
  region  = var.gcp_region
  network = google_compute_network.lab.id

  bgp {
    asn = var.gcp_asn
  }
}

# ==============================================================================
# AWS SIDE OF THE VPN
# ==============================================================================

resource "aws_vpn_gateway" "lab" {
  vpc_id          = aws_vpc.lab.id
  amazon_side_asn = var.aws_asn
  tags            = { Name = "aws-gcp-vpn-vgw" }
}

# One customer gateway per GCP HA VPN interface used. Its ASN is the Cloud
# Router's: AWS's BGP sessions expect that ASN on the other end.
resource "aws_customer_gateway" "gcp" {
  count      = local.connection_count
  ip_address = google_compute_ha_vpn_gateway.gw.vpn_interfaces[count.index].ip_address
  bgp_asn    = var.gcp_asn
  type       = "ipsec.1"
  tags       = { Name = "aws-gcp-vpn-cgw-gcp-if${count.index}" }
}

# ------------------------------------------------------------------------------
# VPN connections: two tunnels each, BGP on both
# ------------------------------------------------------------------------------
#
# The IKE and IPsec settings are pinned to one proposal GCP accepts (IKEv2,
# AES-256, SHA-256, DH group 14), so both ends agree on the first try.
# startup_action = "start" makes AWS dial as well as answer.
# ------------------------------------------------------------------------------

resource "aws_vpn_connection" "gcp" {
  count               = local.connection_count
  vpn_gateway_id      = aws_vpn_gateway.lab.id
  customer_gateway_id = aws_customer_gateway.gcp[count.index].id
  type                = "ipsec.1"
  static_routes_only  = false

  tunnel1_inside_cidr                  = cidrsubnet("169.254.10.0/24", 6, count.index * 2)
  tunnel1_ike_versions                 = ["ikev2"]
  tunnel1_phase1_encryption_algorithms = ["AES256"]
  tunnel1_phase1_integrity_algorithms  = ["SHA2-256"]
  tunnel1_phase1_dh_group_numbers      = [14]
  tunnel1_phase2_encryption_algorithms = ["AES256"]
  tunnel1_phase2_integrity_algorithms  = ["SHA2-256"]
  tunnel1_phase2_dh_group_numbers      = [14]
  tunnel1_startup_action               = "start"

  tunnel2_inside_cidr                  = cidrsubnet("169.254.10.0/24", 6, count.index * 2 + 1)
  tunnel2_ike_versions                 = ["ikev2"]
  tunnel2_phase1_encryption_algorithms = ["AES256"]
  tunnel2_phase1_integrity_algorithms  = ["SHA2-256"]
  tunnel2_phase1_dh_group_numbers      = [14]
  tunnel2_phase2_encryption_algorithms = ["AES256"]
  tunnel2_phase2_integrity_algorithms  = ["SHA2-256"]
  tunnel2_phase2_dh_group_numbers      = [14]
  tunnel2_startup_action               = "start"

  tags = { Name = "aws-gcp-vpn-conn-${count.index + 1}" }
}

# Routes learned over BGP land in the subnet's route table.
resource "aws_vpn_gateway_route_propagation" "vm" {
  vpn_gateway_id = aws_vpn_gateway.lab.id
  route_table_id = aws_route_table.vm.id
}

# ==============================================================================
# GCP SIDE OF THE VPN
# ==============================================================================
#
# The external VPN gateway is GCP's picture of AWS: one interface per AWS
# tunnel outside IP. Two IPs or four, matching tunnel_count.
# ==============================================================================

resource "google_compute_external_vpn_gateway" "aws" {
  name            = "aws-gcp-vpn-aws-gw"
  redundancy_type = var.tunnel_count == 4 ? "FOUR_IPS_REDUNDANCY" : "TWO_IPS_REDUNDANCY"

  dynamic "interface" {
    for_each = local.tunnels
    content {
      id         = interface.value.peer_iface
      ip_address = local.aws_tunnel_facts[interface.key].outside_ip
    }
  }
}

resource "google_compute_vpn_tunnel" "aws" {
  for_each = local.tunnels

  name                            = "aws-gcp-vpn-${each.key}"
  region                          = var.gcp_region
  vpn_gateway                     = google_compute_ha_vpn_gateway.gw.id
  vpn_gateway_interface           = each.value.gcp_iface
  peer_external_gateway           = google_compute_external_vpn_gateway.aws.id
  peer_external_gateway_interface = each.value.peer_iface
  shared_secret                   = local.aws_tunnel_facts[each.key].psk
  router                          = google_compute_router.router.id
  ike_version                     = 2
}

resource "google_compute_router_interface" "aws" {
  for_each   = local.tunnels
  name       = "aws-gcp-vpn-if-${each.key}"
  region     = var.gcp_region
  router     = google_compute_router.router.name
  ip_range   = "${local.aws_tunnel_facts[each.key].gcp_bgp_ip}/30"
  vpn_tunnel = google_compute_vpn_tunnel.aws[each.key].name
}

resource "google_compute_router_peer" "aws" {
  for_each                  = local.tunnels
  name                      = "aws-gcp-vpn-peer-${each.key}"
  region                    = var.gcp_region
  router                    = google_compute_router.router.name
  interface                 = google_compute_router_interface.aws[each.key].name
  peer_ip_address           = local.aws_tunnel_facts[each.key].aws_bgp_ip
  peer_asn                  = var.aws_asn
  advertised_route_priority = 100
}
