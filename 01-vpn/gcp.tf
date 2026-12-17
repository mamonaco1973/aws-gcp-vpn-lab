# ==============================================================================
# GCP SIDE
# ==============================================================================
#
# A custom-mode VPC with one subnet and no Cloud NAT: the VM has no external
# IP, so the only ways in are the VPN and IAP's SSH forwarding.
# ==============================================================================

resource "google_compute_network" "lab" {
  name                    = "aws-gcp-vpn-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "vm" {
  name          = "aws-gcp-vpn-subnet"
  network       = google_compute_network.lab.id
  region        = var.gcp_region
  ip_cidr_range = var.gcp_vm_subnet
}

# ------------------------------------------------------------------------------
# Firewall
# ------------------------------------------------------------------------------

resource "google_compute_firewall" "from_aws" {
  name          = "aws-gcp-vpn-allow-aws"
  network       = google_compute_network.lab.id
  source_ranges = [var.aws_cidr]

  allow {
    protocol = "tcp"
    ports    = ["80"]
  }

  allow {
    protocol = "icmp"
  }
}

# IAP's TCP forwarding comes from this Google range.
resource "google_compute_firewall" "iap_ssh" {
  name          = "aws-gcp-vpn-allow-iap-ssh"
  network       = google_compute_network.lab.id
  source_ranges = ["35.235.240.0/20"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# ------------------------------------------------------------------------------
# SSH key for IAP (the scripts' gcp_run)
# ------------------------------------------------------------------------------
#
# The key goes in the VM's own metadata, so nothing is added to the
# project's metadata or to OS Login. The private key is written next to this
# file (gitignored) for gcloud compute ssh.
# ------------------------------------------------------------------------------

resource "tls_private_key" "gcp_vm" {
  algorithm = "ED25519"
}

resource "local_sensitive_file" "gcp_vm_key" {
  filename        = "${path.module}/aws-gcp-vpn-key.pem"
  content         = tls_private_key.gcp_vm.private_key_openssh
  file_permission = "0600"
}

resource "local_file" "gcp_vm_pub" {
  filename        = "${path.module}/aws-gcp-vpn-key.pem.pub"
  content         = tls_private_key.gcp_vm.public_key_openssh
  file_permission = "0644"
}

# ------------------------------------------------------------------------------
# VM
# ------------------------------------------------------------------------------

data "google_compute_image" "ubuntu" {
  family  = "ubuntu-2604-lts-amd64"
  project = "ubuntu-os-cloud"
}

resource "google_compute_instance" "vm" {
  name         = "aws-gcp-vpn-gcp-vm"
  zone         = var.gcp_zone
  machine_type = var.gcp_machine_type

  boot_disk {
    initialize_params {
      image = data.google_compute_image.ubuntu.self_link
    }
  }

  # No access_config block: no external IP.
  network_interface {
    subnetwork = google_compute_subnetwork.vm.id
  }

  metadata = {
    startup-script         = templatefile("${path.module}/scripts/web.sh.tpl", { cloud = "GCP" })
    ssh-keys               = "vpnlab:${trimspace(tls_private_key.gcp_vm.public_key_openssh)}"
    enable-oslogin         = "FALSE"
    block-project-ssh-keys = "TRUE"
  }

  lifecycle {
    ignore_changes = [boot_disk[0].initialize_params[0].image]
  }
}
