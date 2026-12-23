module "network" {
  source = "../../modules/network"

  name                 = "${var.project}-${var.environment}"
  vpc_cidr             = var.vpc_cidr
  availability_zones   = var.availability_zones
  public_subnet_cidrs  = ["10.10.0.0/20", "10.10.16.0/20"]
  private_subnet_cidrs = ["10.10.32.0/20", "10.10.48.0/20"]

  # Dev stays free: no NAT gateway, so the private subnets have no egress.
  create_nat_gateway = false
  enable_flow_logs   = true

  tags = { Owner = "ahmed" }
}
