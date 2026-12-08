locals {
  name = "point-dr-vpn"
  tags = {
    project     = "point-platform"
    env         = "prod"
    layer       = "shared-vpn"
    managed-by  = "terraform"
    cost-center = "portfolio"
  }
  labels = {
    project     = "point-platform"
    env         = "dr-standby"
    managed-by  = "terraform"
    cost-center = "portfolio"
  }

  tunnel_inside_cidrs = [
    "169.254.10.0/30",
    "169.254.10.4/30",
    "169.254.11.0/30",
    "169.254.11.4/30"
  ]
}
