output "vpc_id" {
  description = "Dev VPC id."
  value       = module.network.vpc_id
}

output "public_subnet_ids" {
  description = "Dev public subnet ids by AZ."
  value       = module.network.public_subnet_ids
}

output "private_subnet_ids" {
  description = "Dev private subnet ids by AZ."
  value       = module.network.private_subnet_ids
}
