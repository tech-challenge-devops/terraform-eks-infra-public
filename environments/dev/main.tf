data "aws_caller_identity" "current" {}

locals {
  # ARN do usuário/role que roda o Terraform (sem o sufixo de sessão de uma role assumida).
  caller_arn = replace(data.aws_caller_identity.current.arn, "/^arn:aws:sts::([0-9]+):assumed-role\\/([^\\/]+)\\/.*$/", "arn:aws:iam::$1:role/$2")

  # Tags de todos os recursos (o provider as aplica por default_tags e os
  # módulos as recebem em var.tags). Servem para rastrear e somar o custo:
  # ative-as em Billing > Cost allocation tags.
  common_tags = {
    Project     = var.project_name
    Application = var.app_name
    Environment = var.environment
    CostCenter  = var.cost_center
    ManagedBy   = "terraform"
    Repository  = "terraform-eks-infra"
  }
}

module "vpc" {
  source = "git::https://github.com/tech-challenge-devops/terraform-eks-vpc-public.git?ref=main"

  project_name       = var.project_name
  environment        = var.environment
  cluster_name       = var.cluster_name
  vpc_cidr           = var.vpc_cidr
  az_count           = var.az_count
  single_nat_gateway = var.single_nat_gateway

  tags = local.common_tags
}

module "eks" {
  source = "git::https://github.com/tech-challenge-devops/terraform-eks-cluster-public.git?ref=main"

  cluster_name       = var.cluster_name
  kubernetes_version = var.kubernetes_version
  private_subnet_ids = module.vpc.private_subnet_ids
  public_subnet_ids  = module.vpc.public_subnet_ids

  node_instance_types = var.node_instance_types
  node_ami_type       = var.node_ami_type
  node_desired_size   = var.node_desired_size
  node_min_size       = var.node_min_size
  node_max_size       = var.node_max_size
  node_capacity_type  = var.node_capacity_type

  tags = local.common_tags
}

module "karpenter" {
  count = var.enable_karpenter ? 1 : 0

  source = "git::https://github.com/tech-challenge-devops/terraform-eks-karpenter-public.git?ref=main"

  cluster_name              = module.eks.cluster_name
  cluster_endpoint          = module.eks.cluster_endpoint
  oidc_provider_arn         = module.eks.oidc_provider_arn
  oidc_provider_url         = module.eks.oidc_provider_url
  private_subnet_ids        = module.vpc.private_subnet_ids
  cluster_security_group_id = module.eks.cluster_security_group_id
  karpenter_version         = var.karpenter_version

  tags = local.common_tags
}

module "argocd" {
  count = var.enable_argocd ? 1 : 0

  source = "git::https://github.com/tech-challenge-devops/terraform-eks-argocd-public.git?ref=main"

  namespace  = "argocd"
  ha_enabled = var.argocd_ha_enabled

  tags = local.common_tags
}

# O ECR é por conta, não por ambiente: crie-o em um só ambiente (create_ecr = true)
# e promova as imagens por tag.
module "ecr" {
  count = var.create_ecr ? 1 : 0

  source = "git::https://github.com/tech-challenge-devops/terraform-eks-ecr-public.git?ref=main"

  tags = local.common_tags
}

module "rds" {
  source = "git::https://github.com/tech-challenge-devops/terraform-eks-rds-public.git?ref=main"

  name_prefix                 = var.cluster_name
  vpc_id                      = module.vpc.vpc_id
  private_subnet_ids          = module.vpc.private_subnet_ids
  allowed_security_group_ids  = [module.eks.cluster_security_group_id]
  instance_class              = var.rds_instance_class
  multi_az                    = var.rds_multi_az
  deletion_protection         = var.rds_deletion_protection
  iam_database_authentication = var.enable_rds_iam_auth
  skip_final_snapshot         = !var.rds_deletion_protection

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# Dados, mensageria e permissões dos microsserviços do ToggleMaster
# ---------------------------------------------------------------------------

locals {
  app_prefix = "${var.app_name}-${var.environment}"
}

# Tabela onde o analytics-service grava os eventos (AWS_DYNAMODB_TABLE).
module "dynamodb" {
  source = "git::https://github.com/tech-challenge-devops/terraform-eks-dynamodb-public.git?ref=main"

  table_name             = "${local.app_prefix}-analytics-events"
  point_in_time_recovery = var.rds_deletion_protection
  deletion_protection    = var.rds_deletion_protection

  tags = local.common_tags
}

# Fila Standard: o evaluation-service publica, o analytics-service consome (AWS_SQS_URL).
module "sqs" {
  source = "git::https://github.com/tech-challenge-devops/terraform-eks-sqs-public.git?ref=main"

  queue_name = "${local.app_prefix}-evaluation-events"

  tags = local.common_tags
}

# Roles IRSA dos pods (evaluation, analytics, KEDA) e acesso de admin ao cluster.
module "iam" {
  source = "git::https://github.com/tech-challenge-devops/terraform-eks-iam-public.git?ref=main"

  name_prefix        = local.app_prefix
  oidc_provider_arn  = module.eks.oidc_provider_arn
  oidc_provider_url  = module.eks.oidc_provider_url
  sqs_queue_arn      = module.sqs.queue_arn
  dynamodb_table_arn = module.dynamodb.table_arn
  create_keda_role   = var.create_keda_role

  # Login no banco por token IAM: uma role por serviço, com rds-db:connect só no usuário <serviço>_app dele.
  service_database_access = local.rds_iam_enabled ? {
    for k, id in module.rds.resource_ids : k => {
      namespace       = k
      service_account = "${k}-service"
      db_resource_id  = id
      db_user         = "${k}_app"
    }
  } : {}

  # Redis com login por IAM: o evaluation-service pode usar o usuário IAM do grupo de replicação.
  elasticache_connect_arns = local.redis_iam_enabled ? [module.redis[0].replication_group_arn, module.redis[0].iam_user_arn] : []

  cluster_name = module.eks.cluster_name
  # O criador do cluster já recebe uma access entry de admin do próprio EKS
  # (bootstrap_cluster_creator_admin_permissions); criar outra para ele falha.
  cluster_admin_principal_arns = [for arn in var.cluster_admin_principal_arns : arn if arn != local.caller_arn]

  tags = local.common_tags
}
