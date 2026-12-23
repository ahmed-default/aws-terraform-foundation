variable "project" {
  description = "Project name used in tags and resource names."
  type        = string
  default     = "platform"
}

variable "environment" {
  description = "Environment this root module manages."
  type        = string
  default     = "prod"
}

variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "eu-west-1"
}

variable "availability_zones" {
  description = "Availability zones for the prod subnets, one CIDR per zone in the module call."
  type        = list(string)
  default     = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
}
