module "network" {
  source = "../../modules/network"

  name                 = "${var.project}-${var.environment}"
  vpc_cidr             = var.vpc_cidr
  availability_zones   = var.availability_zones
  public_subnet_cidrs  = ["10.20.0.0/20", "10.20.16.0/20", "10.20.32.0/20"]
  private_subnet_cidrs = ["10.20.48.0/20", "10.20.64.0/20", "10.20.80.0/20"]

  # Prod pays for egress: the private subnets need a route to the internet.
  create_nat_gateway = true
  enable_flow_logs   = true

  tags = { Owner = "ahmed" }
}
