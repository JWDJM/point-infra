locals {
  tags = {
    project     = "point-platform"
    env         = "shared" # dev·prod 공용
    layer       = "global-ecr"
    managed-by  = "terraform"
    cost-center = "portfolio"
  }
}
