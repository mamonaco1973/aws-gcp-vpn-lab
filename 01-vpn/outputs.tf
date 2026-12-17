output "tunnel_count" {
  value = length(local.tunnels)
}

output "aws_region" {
  value = var.aws_region
}

output "aws_vm_id" {
  value = aws_instance.vm.id
}

output "aws_vm_ip" {
  value = aws_instance.vm.private_ip
}

output "aws_vpn_ids" {
  value = aws_vpn_connection.gcp[*].id
}

output "aws_route_table_id" {
  value = aws_route_table.vm.id
}

output "gcp_region" {
  value = var.gcp_region
}

output "gcp_zone" {
  value = var.gcp_zone
}

output "gcp_vm_name" {
  value = google_compute_instance.vm.name
}

output "gcp_vm_ip" {
  value = google_compute_instance.vm.network_interface[0].network_ip
}

output "gcp_router" {
  value = google_compute_router.router.name
}

output "gcp_gateway_ips" {
  value = google_compute_ha_vpn_gateway.gw.vpn_interfaces[*].ip_address
}

output "gcp_tunnels" {
  value = [for k in sort(keys(local.tunnels)) : google_compute_vpn_tunnel.aws[k].name]
}
