# ---------------------------------------------------------------------------
# Observabilidade (opcional)
#   - kube-prometheus-stack: Prometheus + Grafana (métricas de nós, pods e do
#     próprio Kubernetes, com os painéis prontos).
#   - Loki + Alloy: logs de todos os pods, consultados dentro do Grafana.
#   - Headlamp: painel web do cluster (workloads, eventos, logs, YAML).
# Tudo sem disco persistente (sem EBS): dados de métricas e logs são curtos e
# se perdem ao reiniciar o pod. Para guardar histórico, ligue volumes e
# aumente a retenção antes de usar em produção.
# Com o domínio ligado, o acesso sai pelo mesmo NLB/ACM do Ingress:
#   https://grafana.<domínio>  e  https://headlamp.<domínio>
# Sem domínio, use kubectl port-forward (veja os outputs).
# ---------------------------------------------------------------------------

locals {
  grafana_host  = "grafana.${local.base_domain}"
  headlamp_host = "headlamp.${local.base_domain}"

  # Os hosts só viram Ingress quando o domínio e o nginx estão ligados.
  # Sem nenhum IP liberado em admin_allowed_cidrs, NÃO há Ingress: o acesso é
  # só por port-forward. Com IPs, o Nginx recusa qualquer outro endereço.
  admin_ingress    = local.enable_domain && length(var.admin_allowed_cidrs) > 0
  grafana_ingress  = var.enable_monitoring && local.admin_ingress
  headlamp_ingress = var.enable_headlamp && local.admin_ingress

  admin_ingress_annotations = {
    "nginx.ingress.kubernetes.io/whitelist-source-range" = join(",", var.admin_allowed_cidrs)
  }

  loki_push_url = "http://loki.monitoring.svc.cluster.local:3100/loki/api/v1/push"
}

resource "kubernetes_namespace_v1" "monitoring" {
  count = var.enable_monitoring ? 1 : 0

  metadata {
    name   = "monitoring"
    labels = merge(local.common_tags, { "app.kubernetes.io/part-of" = "observabilidade" })
  }

  depends_on = [module.eks]
}

resource "random_password" "grafana_admin" {
  count = var.enable_monitoring ? 1 : 0

  length  = 24
  special = false
}

resource "helm_release" "kube_prometheus_stack" {
  count = var.enable_monitoring ? 1 : 0

  name       = "kube-prometheus-stack"
  namespace  = kubernetes_namespace_v1.monitoring[0].metadata[0].name
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = var.kube_prometheus_stack_chart_version
  timeout    = 900

  values = [yamlencode({
    fullnameOverride = "kps"

    alertmanager = { enabled = false }

    # Cada nó t4g.medium aceita só 17 pods e o DaemonSet precisaria de uma vaga em
    # todos eles. Sem ele, CPU/memória de pods e contêineres seguem vindo do kubelet.
    nodeExporter = { enabled = false }

    # O EKS não expõe estes componentes do plano de controle.
    kubeEtcd              = { enabled = false }
    kubeControllerManager = { enabled = false }
    kubeScheduler         = { enabled = false }
    kubeProxy             = { enabled = false }

    prometheus = {
      prometheusSpec = {
        retention = "3d"
        # Coleta os ServiceMonitors/PodMonitors de qualquer release, não só os desta.
        serviceMonitorSelectorNilUsesHelmValues = false
        podMonitorSelectorNilUsesHelmValues     = false
        resources = {
          requests = { cpu = "200m", memory = "768Mi" }
          limits   = { memory = "1536Mi" }
        }
      }
    }

    grafana = {
      adminUser     = "admin"
      adminPassword = random_password.grafana_admin[0].result

      resources = {
        requests = { cpu = "50m", memory = "128Mi" }
        limits   = { memory = "384Mi" }
      }

      "grafana.ini" = {
        server = {
          domain   = local.grafana_host
          root_url = local.grafana_ingress ? "https://${local.grafana_host}" : "%(protocol)s://%(domain)s:%(http_port)s/"
        }
        users = { allow_sign_up = false }
      }

      ingress = {
        enabled          = local.grafana_ingress
        ingressClassName = "nginx"
        annotations      = local.admin_ingress_annotations
        hosts            = [local.grafana_host]
        path             = "/"
      }

      additionalDataSources = var.enable_loki ? [{
        name   = "Loki"
        type   = "loki"
        access = "proxy"
        url    = "http://loki.monitoring.svc.cluster.local:3100"
      }] : []
    }

    prometheusOperator = {
      resources = {
        requests = { cpu = "50m", memory = "64Mi" }
        limits   = { memory = "256Mi" }
      }
    }
  })]

  depends_on = [module.eks, helm_release.ingress_nginx]
}

resource "helm_release" "loki" {
  count = var.enable_monitoring && var.enable_loki ? 1 : 0

  name       = "loki"
  namespace  = kubernetes_namespace_v1.monitoring[0].metadata[0].name
  repository = "https://grafana.github.io/helm-charts"
  chart      = "loki"
  version    = var.loki_chart_version
  timeout    = 600

  values = [yamlencode({
    deploymentMode = "SingleBinary"

    loki = {
      auth_enabled = false
      commonConfig = { replication_factor = 1 }
      storage      = { type = "filesystem" }
      schemaConfig = {
        configs = [{
          from         = "2024-04-01"
          store        = "tsdb"
          object_store = "filesystem"
          schema       = "v13"
          index        = { prefix = "loki_index_", period = "24h" }
        }]
      }
      limits_config = { retention_period = "72h" }
      compactor = {
        retention_enabled    = true
        delete_request_store = "filesystem"
      }
    }

    singleBinary = {
      replicas    = 1
      persistence = { enabled = false }
      # Sem persistência o chart não monta nada em /var/loki (sistema de arquivos
      # somente leitura) e o Loki não sobe: monta um volume temporário ali.
      extraVolumes      = [{ name = "storage", emptyDir = {} }]
      extraVolumeMounts = [{ name = "storage", mountPath = "/var/loki" }]
      resources = {
        requests = { cpu = "100m", memory = "256Mi" }
        limits   = { memory = "768Mi" }
      }
    }

    # Modo "SingleBinary": os demais alvos ficam desligados.
    read           = { replicas = 0 }
    write          = { replicas = 0 }
    backend        = { replicas = 0 }
    ingester       = { replicas = 0 }
    querier        = { replicas = 0 }
    queryFrontend  = { replicas = 0 }
    queryScheduler = { replicas = 0 }
    distributor    = { replicas = 0 }
    compactor      = { replicas = 0 }
    indexGateway   = { replicas = 0 }
    gateway        = { enabled = false }
    chunksCache    = { enabled = false }
    resultsCache   = { enabled = false }
    lokiCanary     = { enabled = false }
    test           = { enabled = false }
    minio          = { enabled = false }
    sidecar        = { rules = { enabled = false } }
  })]

  depends_on = [module.eks]
}

resource "helm_release" "alloy" {
  count = var.enable_monitoring && var.enable_loki ? 1 : 0

  name       = "alloy"
  namespace  = kubernetes_namespace_v1.monitoring[0].metadata[0].name
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = var.alloy_chart_version
  timeout    = 600

  # Um único Alloy lê os logs de todos os pods pela API do Kubernetes e envia
  # ao Loki. Como é uma só réplica, não há log duplicado.
  values = [yamlencode({
    controller = { type = "deployment", replicas = 1 }
    alloy = {
      resources = {
        requests = { cpu = "50m", memory = "128Mi" }
        limits   = { memory = "384Mi" }
      }
      configMap = {
        content = <<-ALLOY
          discovery.kubernetes "pods" {
            role = "pod"
          }

          discovery.relabel "pods" {
            targets = discovery.kubernetes.pods.targets

            rule {
              source_labels = ["__meta_kubernetes_namespace"]
              target_label  = "namespace"
            }
            rule {
              source_labels = ["__meta_kubernetes_pod_name"]
              target_label  = "pod"
            }
            rule {
              source_labels = ["__meta_kubernetes_pod_container_name"]
              target_label  = "container"
            }
            rule {
              source_labels = ["__meta_kubernetes_pod_label_app"]
              target_label  = "app"
            }
          }

          loki.source.kubernetes "pods" {
            targets    = discovery.relabel.pods.output
            forward_to = [loki.write.default.receiver]
          }

          loki.write "default" {
            endpoint {
              url = "${local.loki_push_url}"
            }
          }
        ALLOY
      }
    }
  })]

  depends_on = [helm_release.loki]
}

resource "helm_release" "headlamp" {
  count = var.enable_headlamp ? 1 : 0

  name             = "headlamp"
  namespace        = "headlamp"
  create_namespace = true
  repository       = "https://kubernetes-sigs.github.io/headlamp/"
  chart            = "headlamp"
  version          = var.headlamp_chart_version

  values = [yamlencode({
    ingress = {
      enabled          = local.headlamp_ingress
      ingressClassName = "nginx"
      annotations      = local.admin_ingress_annotations
      hosts = [{
        host  = local.headlamp_host
        paths = [{ path = "/", type = "Prefix" }]
      }]
    }
    resources = {
      requests = { cpu = "20m", memory = "64Mi" }
      limits   = { memory = "256Mi" }
    }
  })]

  depends_on = [module.eks, helm_release.ingress_nginx]
}
