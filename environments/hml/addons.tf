# ---------------------------------------------------------------------------
# Add-ons do cluster exigidos pelo ToggleMaster
#   - Metrics Server: métricas de CPU/memória para o HPA.
#   - Nginx Ingress Controller: um Load Balancer (NLB) para todos os serviços.
#   - KEDA (opcional): escala o analytics-service pela fila SQS.
# Como os providers helm/kubernetes dependem do cluster, no primeiro apply de um
# ambiente novo estes recursos entram na segunda execução (veja o README).
# ---------------------------------------------------------------------------

resource "helm_release" "metrics_server" {
  count = var.enable_metrics_server ? 1 : 0

  name       = "metrics-server"
  namespace  = "kube-system"
  repository = "https://kubernetes-sigs.github.io/metrics-server/"
  chart      = "metrics-server"
  version    = var.metrics_server_chart_version

  depends_on = [module.eks]
}

locals {
  # Tags do Network Load Balancer que o Service do Nginx Ingress cria (o
  # Kubernetes o cria fora do Terraform, então as tags vão por annotation).
  ingress_lb_tags = join(",", [
    for k, v in merge(local.common_tags, {
      Name      = "${local.app_prefix}-ingress-nginx"
      Module    = "terraform-eks-infra"
      Component = "load-balancer"
    }) : "${k}=${v}"
  ])
}

resource "helm_release" "ingress_nginx" {
  count = var.enable_ingress_nginx ? 1 : 0

  name             = "ingress-nginx"
  namespace        = "ingress-nginx"
  create_namespace = true
  repository       = "https://kubernetes.github.io/ingress-nginx"
  chart            = "ingress-nginx"
  version          = var.ingress_nginx_chart_version

  # Espera o Load Balancer receber o endereço (o DNS em dns.tf usa o hostname).
  wait    = true
  timeout = 900

  values = [yamlencode({
    controller = {
      ingressClassResource = {
        name    = "nginx"
        default = true
      }
      service = {
        type = "LoadBalancer"
        # Local mantém o IP real do cliente (sem NAT do kube-proxy): é o que
        # permite ao Nginx liberar o Grafana/Headlamp só para os IPs de admin_allowed_cidrs.
        # NÃO use a annotation aws-load-balancer-proxy-protocol: ela vale só para ELB
        # clássico; no NLB ela não faz nada e o Nginx com use-proxy-protocol fecha a
        # conexão sem resposta (ERR_EMPTY_RESPONSE).
        externalTrafficPolicy = "Local"
        annotations = merge(
          {
            "service.beta.kubernetes.io/aws-load-balancer-type"   = "nlb"
            "service.beta.kubernetes.io/aws-load-balancer-scheme" = "internet-facing"

            "service.beta.kubernetes.io/aws-load-balancer-additional-resource-tags" = local.ingress_lb_tags
          },
          # Com domínio, o NLB encerra o TLS na porta 443 com o certificado do
          # ACM e entrega HTTP ao Nginx (dns.tf).
          local.enable_domain ? {
            "service.beta.kubernetes.io/aws-load-balancer-ssl-cert"         = module.acm[0].certificate_arn
            "service.beta.kubernetes.io/aws-load-balancer-ssl-ports"        = "https"
            "service.beta.kubernetes.io/aws-load-balancer-backend-protocol" = "tcp"
          } : {}
        )
        targetPorts = {
          http  = "http"
          https = local.enable_domain ? "http" : "https"
        }
      }
      resources = {
        requests = { cpu = "100m", memory = "128Mi" }
        limits   = { cpu = "500m", memory = "256Mi" }
      }
    }
  })]

  depends_on = [module.eks]
}

resource "helm_release" "keda" {
  count = var.enable_keda ? 1 : 0

  name             = "keda"
  namespace        = "keda"
  create_namespace = true
  repository       = "https://kedacore.github.io/charts"
  chart            = "keda"
  version          = var.keda_chart_version

  # O operador do KEDA assume a role IRSA criada pelo terraform-eks-iam para
  # ler a profundidade da fila (TriggerAuthentication com identityOwner: keda).
  values = [yamlencode({
    podIdentity = {
      aws = {
        irsa = {
          enabled = true
          roleArn = coalesce(module.iam.keda_irsa_role_arn, "")
        }
      }
    }
  })]

  depends_on = [module.eks]
}
