# GKE 접속 정보 — gcloud container clusters get-credentials <cluster_name> --location <location> --dns-endpoint
output "cluster_name" { value = module.gke.cluster_name }
output "location" { value = module.gke.location }
output "dns_endpoint" { value = module.gke.dns_endpoint }
