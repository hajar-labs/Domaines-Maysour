variable "instance_type" {
  description = "Type d'instance EC2 pour Odoo (2 Go de RAM minimum)"
  type        = string
  default     = "t3.small"
}

# --- Image Ubuntu 22.04 ---
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# --- Rôle de l'instance : accès par SSM (pas de port 22 ouvert) ---
resource "aws_iam_role" "odoo" {
  name = "${var.name_prefix}-odoo-role"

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
  role       = aws_iam_role.odoo.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "odoo" {
  name = "${var.name_prefix}-odoo-profile"
  role = aws_iam_role.odoo.name
}

# --- Instance EC2 + Odoo ---
resource "aws_instance" "odoo" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.odoo.id]
  iam_instance_profile   = aws_iam_instance_profile.odoo.name

  user_data = templatefile("${path.module}/userdata.sh.tftpl", {
    eip = aws_eip.odoo.public_ip
  })
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    encrypted   = true
  }

  tags = { Name = "${var.name_prefix}-odoo" }
}

# --- Elastic IP fixe associée à l'instance ---
resource "aws_eip_association" "odoo" {
  instance_id   = aws_instance.odoo.id
  allocation_id = aws_eip.odoo.id
}

output "odoo_instance_id" {
  value = aws_instance.odoo.id
}

output "odoo_url" {
  value = "https://${aws_eip.odoo.public_ip}"
}
