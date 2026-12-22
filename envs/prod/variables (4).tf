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

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
}
