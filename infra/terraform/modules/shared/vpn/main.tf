# AWS VGW(#264) ↔ GCP HA VPN — 터널 4개·BGP 4세션 (IKEv2)
# PSK 는 AWS 가 생성 → GCP 터널에 전달. state 에만 남고 레포·tfvars 에는 없다

resource "google_compute_ha_vpn_gateway" "this" {
  name    = "${var.name}-havpn"
  region  = var.region
  network = var.gcp_network_id
}
resource "aws_customer_gateway" "this" {
  count      = 2
  bgp_asn    = var.gcp_asn
  ip_address = google_compute_ha_vpn_gateway.this.vpn_interfaces[count.index].ip_address
  type       = "ipsec.1"
  tags       = merge(var.tags, { Name = "${var.name}-cgw-${count.index}" })
}
resource "aws_vpn_connection" "this" {
  count                = 2
  vpn_gateway_id       = var.aws_vgw_id
  customer_gateway_id  = aws_customer_gateway.this[count.index].id
  type                 = "ipsec.1"
  static_routes_only   = false
  tunnel1_inside_cidr  = var.tunnel_inside_cidrs[count.index * 2]
  tunnel2_inside_cidr  = var.tunnel_inside_cidrs[count.index * 2 + 1]
  tunnel1_ike_versions = ["ikev2"]
  tunnel2_ike_versions = ["ikev2"]

  tags = merge(var.tags, { Name = "${var.name}-vpn-${count.index}" })
}
locals {
  aws_tunnels = flatten([
    for c in aws_vpn_connection.this : [
      { address = c.tunnel1_address, psk = c.tunnel1_preshared_key, vgw_ip = c.tunnel1_vgw_inside_address, cgw_ip = c.tunnel1_cgw_inside_address },
      { address = c.tunnel2_address, psk = c.tunnel2_preshared_key, vgw_ip = c.tunnel2_vgw_inside_address, cgw_ip = c.tunnel2_cgw_inside_address },
    ]
  ])
}

# ── AWS 쪽 정보 (상대 게이트웨이)
resource "google_compute_external_vpn_gateway" "aws" {
  name            = "${var.name}-aws-gw"
  redundancy_type = "FOUR_IPS_REDUNDANCY" # AWS 터널 IP 4개
  labels          = var.labels

  dynamic "interface" {
    for_each = local.aws_tunnels
    content {
      id         = interface.key
      ip_address = interface.value.address
    }
  }
}

resource "google_compute_vpn_tunnel" "this" {
  count = 4

  name                            = "${var.name}-tunnel-${count.index}"
  region                          = var.region
  vpn_gateway                     = google_compute_ha_vpn_gateway.this.id
  vpn_gateway_interface           = floor(count.index / 2)
  peer_external_gateway           = google_compute_external_vpn_gateway.aws.id
  peer_external_gateway_interface = count.index
  shared_secret                   = local.aws_tunnels[count.index].psk
  router                          = var.gcp_router_name
  ike_version                     = 2
  labels                          = var.labels
}

# 터널마다 Cloud Router 인터페이스(터널 안쪽 IP) + BGP 피어
#   inside_cidr 예: 169.254.21.0/30 → AWS(VGW) = .1, GCP(Cloud Router) = .2
resource "google_compute_router_interface" "this" {
  count      = 4
  name       = "${var.name}-if-${count.index}"
  region     = var.region
  router     = var.gcp_router_name
  ip_range   = "${local.aws_tunnels[count.index].cgw_ip}/30"
  vpn_tunnel = google_compute_vpn_tunnel.this[count.index].name
}

resource "google_compute_router_peer" "this" {
  count                     = 4
  name                      = "${var.name}-bgp-${count.index}"
  region                    = var.region
  router                    = var.gcp_router_name
  interface                 = google_compute_router_interface.this[count.index].name
  peer_ip_address           = local.aws_tunnels[count.index].vgw_ip
  peer_asn                  = var.aws_asn
  advertised_route_priority = 100
}
