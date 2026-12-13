# ---------------------------------------------------------------------------
# Nós do Karpenter: EC2NodeClass + NodePool
# O Karpenter decide quantos nós subir e de qual tipo, conforme os pods pendentes, e
# também consolida/encerra nós ociosos. Só Spot, só Graviton (arm64) e só instâncias
# pequenas e baratas (família t4g/m/c/r de 6ª geração em diante, até 2xlarge).
# Spot pode ser interrompido com 2 minutos de aviso: o Karpenter ouve a fila de
# interrupção do módulo e move os pods antes.
# Para o plan funcionar o Karpenter já precisa estar instalado (CRDs): em ambiente
# novo, rode o apply duas vezes ou use enable_karpenter_nodepool = false na primeira.
# ---------------------------------------------------------------------------
variable "enable_karpenter_nodepool" {
  description = "Cria o EC2NodeClass e o NodePool do Karpenter (nós Spot Graviton). Exige enable_karpenter = true e os CRDs já instalados"
  type        = bool
  default     = true
}

variable "karpenter_instance_families" {
  description = "Famílias de instância que o Karpenter pode usar (Graviton, econômicas)"
  type        = list(string)
  default     = ["t4g", "c6g", "c7g", "m6g", "m7g", "r6g", "r7g"]
}

variable "karpenter_instance_sizes" {
  description = "Tamanhos permitidos (pequenos, para não pagar por máquina grande à toa)"
  type        = list(string)
  default     = ["medium", "large", "xlarge", "2xlarge"]
}

variable "karpenter_zones" {
  description = "Zonas de disponibilidade onde o Karpenter pode criar nós Spot para os apps"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "karpenter_node_limit" {
  description = "Máximo de nós que o Karpenter pode criar (limite de custo)"
  type        = number
  default     = 8
}

variable "karpenter_cpu_limit" {
  description = "Teto de vCPUs somadas dos nós do Karpenter (segundo limite de custo; 8 nós de até 4 vCPU cabem em 32)"
  type        = number
  default     = 32
}

locals {
  karpenter_nodepool_enabled = var.enable_karpenter && var.enable_karpenter_nodepool
}

resource "kubernetes_manifest" "karpenter_ec2nodeclass" {
  count = local.karpenter_nodepool_enabled ? 1 : 0

  manifest = {
    apiVersion = "karpenter.k8s.aws/v1"
    kind       = "EC2NodeClass"
    metadata   = { name = "default" }
    spec = {
      amiFamily = "AL2023"
      # A AL2023 escolhe a AMI arm64 sozinha para instâncias Graviton.
      amiSelectorTerms = [{ alias = "al2023@latest" }]
      instanceProfile  = module.karpenter[0].node_instance_profile_name
      # Por ID (e não pela tag karpenter.sh/discovery): o controlador estava com "no subnets found"
      # e o NodePool ficava "not ready". Subnets privadas e Security Group do cluster, direto do Terraform.
      subnetSelectorTerms        = [for id in module.vpc.private_subnet_ids : { id = id }]
      securityGroupSelectorTerms = [{ id = module.eks.cluster_security_group_id }]
      # Sem estas tags os nós do Karpenter não aparecem no custo por projeto/ambiente.
      tags = merge(local.common_tags, {
        Name      = "${module.eks.cluster_name}-karpenter-node"
        ManagedBy = "karpenter"
        Component = "karpenter-node"
      })
    }
  }

  depends_on = [module.karpenter]
}

resource "kubernetes_manifest" "karpenter_nodepool" {
  count = local.karpenter_nodepool_enabled ? 1 : 0

  manifest = {
    apiVersion = "karpenter.sh/v1"
    kind       = "NodePool"
    metadata   = { name = "default" }
    spec = {
      template = {
        metadata = { labels = { workload = "apps" } }
        spec = {
          requirements = [
            { key = "kubernetes.io/arch", operator = "In", values = ["arm64"] },
            { key = "karpenter.sh/capacity-type", operator = "In", values = ["spot"] },
            { key = "topology.kubernetes.io/zone", operator = "In", values = var.karpenter_zones },
            { key = "karpenter.k8s.aws/instance-family", operator = "In", values = var.karpenter_instance_families },
            { key = "karpenter.k8s.aws/instance-size", operator = "In", values = var.karpenter_instance_sizes },
          ]
          # Só os apps (que tolerem workload=apps) vão para os nós Spot; o resto fica nos nós on-demand.
          taints = [{ key = "workload", value = "apps", effect = "NoSchedule" }]
          nodeClassRef = {
            group = "karpenter.k8s.aws"
            kind  = "EC2NodeClass"
            name  = "default"
          }
          expireAfter = "168h"
        }
      }
      limits = { nodes = tostring(var.karpenter_node_limit), cpu = tostring(var.karpenter_cpu_limit) }
      disruption = {
        consolidationPolicy = "WhenEmptyOrUnderutilized"
        consolidateAfter    = "1m"
        budgets             = [{ nodes = "20%" }]
      }
    }
  }

  depends_on = [kubernetes_manifest.karpenter_ec2nodeclass]
}

output "karpenter_nodepool" {
  description = "NodePool do Karpenter (Spot, Graviton, econômico); ver nós: kubectl get nodeclaims,nodes -L karpenter.sh/capacity-type,node.kubernetes.io/instance-type"
  value       = local.karpenter_nodepool_enabled ? "default (spot, arm64, ${join("/", var.karpenter_instance_families)}, até ${var.karpenter_node_limit} nós / ${var.karpenter_cpu_limit} vCPU)" : null
}

# O primeiro pedido de Spot da conta exige o papel de serviço AWSServiceRoleForEC2Spot. Sem ele o
# Karpenter não consegue lançar instâncias Spot. Só cria se a conta ainda não tiver o papel
# (criar de novo daria erro "already exists").
data "aws_iam_roles" "spot_service_linked_role" {
  path_prefix = "/aws-service-role/spot.amazonaws.com/"
}

resource "aws_iam_service_linked_role" "spot" {
  count = length(data.aws_iam_roles.spot_service_linked_role.names) == 0 ? 1 : 0

  aws_service_name = "spot.amazonaws.com"
  description      = "Permite ao EC2 Spot lançar e gerenciar instâncias Spot (Karpenter e node group)"
}

# Os nós criados pelo Karpenter usam um papel IAM próprio. Sem uma Access Entry
# (o managed node group cria a dele sozinho), o kubelet é rejeitado e o nó nunca
# entra no cluster: o nodeclaim fica com READY=Unknown até expirar.
resource "aws_eks_access_entry" "karpenter_node" {
  count = var.enable_karpenter ? 1 : 0

  cluster_name  = module.eks.cluster_name
  principal_arn = module.karpenter[0].node_iam_role_arn
  type          = "EC2_LINUX"

  tags = {
    Name = "${module.eks.cluster_name}-karpenter-node"
  }
}
