# ==============================================================================
# AWS SIDE
# ==============================================================================
#
# A VPC with one private subnet and no internet gateway or NAT: the only way
# in or out is the VPN, plus the SSM endpoints used to run commands on the VM.
# ==============================================================================

resource "aws_vpc" "lab" {
  cidr_block           = var.aws_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "aws-gcp-vpn-vpc" }
}

data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_subnet" "vm" {
  vpc_id            = aws_vpc.lab.id
  cidr_block        = var.aws_vm_subnet
  availability_zone = data.aws_availability_zones.available.names[0]
  tags              = { Name = "aws-gcp-vpn-subnet" }
}

resource "aws_route_table" "vm" {
  vpc_id = aws_vpc.lab.id
  tags   = { Name = "aws-gcp-vpn-rt" }
}

resource "aws_route_table_association" "vm" {
  subnet_id      = aws_subnet.vm.id
  route_table_id = aws_route_table.vm.id
}

# ------------------------------------------------------------------------------
# Security groups
# ------------------------------------------------------------------------------

resource "aws_security_group" "vm" {
  name        = "aws-gcp-vpn-vm-sg"
  description = "HTTP and ping from the GCP VPC"
  vpc_id      = aws_vpc.lab.id

  ingress {
    description = "HTTP from GCP"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = [var.gcp_cidr]
  }

  ingress {
    description = "Ping from GCP"
    from_port   = -1
    to_port     = -1
    protocol    = "icmp"
    cidr_blocks = [var.gcp_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "aws-gcp-vpn-vm-sg" }
}

resource "aws_security_group" "endpoints" {
  name        = "aws-gcp-vpn-endpoints-sg"
  description = "HTTPS from the VPC to the SSM endpoints"
  vpc_id      = aws_vpc.lab.id

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.aws_cidr]
  }

  tags = { Name = "aws-gcp-vpn-endpoints-sg" }
}

# ------------------------------------------------------------------------------
# SSM endpoints (no NAT, no internet gateway)
# ------------------------------------------------------------------------------

resource "aws_vpc_endpoint" "ssm" {
  for_each            = toset(["ssm", "ssmmessages", "ec2messages"])
  vpc_id              = aws_vpc.lab.id
  service_name        = "com.amazonaws.${var.aws_region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.vm.id]
  security_group_ids  = [aws_security_group.endpoints.id]
  private_dns_enabled = true
  tags                = { Name = "aws-gcp-vpn-${each.key}" }
}

# ------------------------------------------------------------------------------
# VM
# ------------------------------------------------------------------------------

resource "aws_iam_role" "vm" {
  name = "aws-gcp-vpn-aws-vm-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.vm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "vm" {
  name = "aws-gcp-vpn-aws-vm-profile"
  role = aws_iam_role.vm.name
}

data "aws_ssm_parameter" "ubuntu_26_04" {
  name = "/aws/service/canonical/ubuntu/server/26.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_instance" "vm" {
  ami                    = data.aws_ssm_parameter.ubuntu_26_04.value
  instance_type          = var.aws_instance_type
  subnet_id              = aws_subnet.vm.id
  vpc_security_group_ids = [aws_security_group.vm.id]
  iam_instance_profile   = aws_iam_instance_profile.vm.name

  user_data = templatefile("${path.module}/scripts/web.sh.tpl", {
    cloud = "AWS"
  })

  # User data only runs on first boot, so a change needs a new instance.
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required"
  }

  tags = { Name = "aws-gcp-vpn-aws-vm" }

  # The SSM agent registers through the endpoints, so they come first.
  depends_on = [aws_vpc_endpoint.ssm]

  lifecycle {
    ignore_changes = [ami]
  }
}

