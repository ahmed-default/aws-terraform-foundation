output "vpc_id" {
  description = "Prod VPC id."
  value       = module.network.vpc_id
}

output "public_subnet_ids" {
  description = "Prod public subnet ids by AZ."
  value       = module.network.public_subnet_ids
}

output "private_subnet_ids" {
  description = "Prod private subnet ids by AZ."
  value       = module.network.private_subnet_ids
}
