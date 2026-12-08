module "vpn" {
  source              = "../../modules/shared/vpn"
  name                = local.name
  region              = var.gcp_region
  gcp_network_id      = data.terraform_remote_state.gcp_standby.outputs.network_name
  gcp_router_name     = data.terraform_remote_state.gcp_standby.outputs.router_name
  aws_vgw_id          = data.terraform_remote_state.aws_network.outputs.vgw_id
  gcp_asn             = 64514
  aws_asn             = 64512
  tunnel_inside_cidrs = local.tunnel_inside_cidrs
  labels              = local.labels
  tags                = local.tags
}
