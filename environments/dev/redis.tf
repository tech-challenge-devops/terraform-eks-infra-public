# ---------------------------------------------------------------------------
# Redis (ElastiCache) do evaluation-service: cache da decisão das flags.
# Módulo terraform-eks-redis. Fica nas subnets privadas e só o Security Group
# do cluster alcança a porta 6379. O ElastiCache não pode ser parado: ele não
# entra na agenda de liga/desliga (enable_redis = false o apaga).
# ---------------------------------------------------------------------------
variable "enable_redis" {
  description = "Cria o Redis (ElastiCache) do evaluation-service"
  type        = bool
  default     = true
}

variable "redis_node_type" {
  description = "Tipo do nó do Redis (Graviton, mais barato que x86)"
  type        = string
  default     = "cache.t4g.micro"
}

variable "enable_redis_iam_auth" {
  description = "Login no Redis por token IAM (sem senha). Liga o TLS em trânsito e, ao ligar em um Redis já criado, SUBSTITUI o grupo de replicação (o endpoint muda: atualize REDIS_URL)"
  type        = bool
  default     = true
}

locals {
  redis_iam_enabled = var.enable_redis && var.enable_redis_iam_auth
}

module "redis" {
  count = var.enable_redis ? 1 : 0

  source = "git::https://github.com/tech-challenge-devops/terraform-eks-redis-public.git?ref=main"

  name_prefix                = local.app_prefix
  vpc_id                     = module.vpc.vpc_id
  private_subnet_ids         = module.vpc.private_subnet_ids
  allowed_security_group_ids = [module.eks.cluster_security_group_id]
  node_type                  = var.redis_node_type
  iam_auth_enabled           = var.enable_redis_iam_auth

  tags = local.common_tags
}

output "redis_url" {
  description = "REDIS_URL do evaluation-service (vai no secret K8S_SECRET_ENV)"
  value       = var.enable_redis ? module.redis[0].redis_url : null
}

output "redis_iam_login" {
  description = "Dados do login IAM no Redis do evaluation-service (REDIS_URL, REDIS_USER, REDIS_REPLICATION_GROUP_ID)"
  value = local.redis_iam_enabled ? {
    redis_url            = module.redis[0].redis_url
    user                 = module.redis[0].iam_user_name
    replication_group_id = module.redis[0].replication_group_id
  } : null
}
