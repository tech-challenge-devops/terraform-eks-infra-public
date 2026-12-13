# ---------------------------------------------------------------------------
# Domínio techchallenge.cloud
#   - terraform-eks-acm: certificado *.<ambiente>.techchallenge.cloud, validado
#     por DNS. O NLB do Nginx Ingress encerra o HTTPS com ele.
#   - terraform-eks-dns: api.<ambiente> e *.<ambiente> apontando para o NLB.
# A zona é lida (não criada), então um destroy do ambiente remove só os
# registros e o certificado dele.
#
#   dev -> https://api.dev.techchallenge.cloud
#   hml -> https://api.hml.techchallenge.cloud
#   prd -> https://api.techchallenge.cloud
# ---------------------------------------------------------------------------

locals {
  enable_domain = var.enable_domain && var.enable_ingress_nginx
  base_domain   = var.domain_subdomain == "" ? var.domain_zone_name : "${var.domain_subdomain}.${var.domain_zone_name}"

  # Endereço do NLB criado pelo Service do Nginx Ingress. O helm_release espera
  # o Load Balancer ficar pronto (wait = true), então o hostname já existe aqui.
  ingress_hostname = try(data.kubernetes_service_v1.ingress_nginx[0].status[0].load_balancer[0].ingress[0].hostname, "")
}

module "acm" {
  count = local.enable_domain ? 1 : 0

  source = "git::https://github.com/tech-challenge-devops/terraform-eks-acm-public.git?ref=v1.0.0"

  domain_name               = local.base_domain
  subject_alternative_names = ["*.${local.base_domain}"]
  zone_id                   = module.dns[0].zone_id

  tags = local.common_tags
}

data "kubernetes_service_v1" "ingress_nginx" {
  count = local.enable_domain ? 1 : 0

  metadata {
    name      = "ingress-nginx-controller"
    namespace = "ingress-nginx"
  }

  depends_on = [helm_release.ingress_nginx]
}

module "dns" {
  count = local.enable_domain ? 1 : 0

  source = "git::https://github.com/tech-challenge-devops/terraform-eks-dns-public.git?ref=v1.0.0"

  zone_name = var.domain_zone_name
  subdomain = var.domain_subdomain

  records = {
    api = {
      name   = var.api_subdomain
      values = [local.ingress_hostname]
    }
    # Qualquer outro subdomínio do ambiente chega ao mesmo Ingress; um serviço
    # novo só precisa de um Ingress com host, sem mudar o DNS.
    wildcard = {
      name   = "*"
      values = [local.ingress_hostname]
    }
  }
}
