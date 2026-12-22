output "vpc_id" {
  description = "ID of the VPC."
  value       = aws_vpc.this.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC."
  value       = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  description = "Public subnet IDs, keyed by availability zone."
  value       = { for az, s in aws_subnet.public : az => s.id }
}

output "private_subnet_ids" {
  description = "Private subnet IDs, keyed by availability zone."
  value       = { for az, s in aws_subnet.private : az => s.id }
}

output "availability_zones" {
  description = "Availability zones the subnets are spread across."
  value       = local.azs
}

output "nat_gateway_public_ip" {
  description = "Public IP of the NAT gateway, or null when none is created."
  value       = var.create_nat_gateway ? aws_eip.nat[0].public_ip : null
}
