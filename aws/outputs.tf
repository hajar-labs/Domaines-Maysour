output "vpc_id" {
  value = aws_vpc.main.id
}

output "public_subnet_id" {
  value = aws_subnet.public.id
}

output "odoo_security_group_id" {
  value = aws_security_group.odoo.id
}

output "odoo_elastic_ip" {
  description = "Adresse IP fixe d'Odoo (à donner à A si besoin)"
  value       = aws_eip.odoo.public_ip
}
