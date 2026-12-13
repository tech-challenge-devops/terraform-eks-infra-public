output "vpc_id" {
  description = "ID da VPC criada"
  value       = module.vpc.vpc_id
}

output "public_subnet_ids" {
  description = "IDs das subnets públicas"
  value       = module.vpc.public_subnet_ids
}

output "private_subnet_ids" {
  description = "IDs das subnets privadas"
  value       = module.vpc.private_subnet_ids
}

output "cluster_name" {
  description = "Nome do cluster EKS"
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "Endpoint da API do cluster EKS"
  value       = module.eks.cluster_endpoint
}

output "cluster_certificate_authority_data" {
  description = "Certificado CA do cluster (base64) para configuração do kubeconfig"
  value       = module.eks.cluster_certificate_authority_data
  sensitive   = true
}

output "oidc_provider_arn" {
  description = "ARN do provedor OIDC do cluster, usado para IRSA"
  value       = module.eks.oidc_provider_arn
}

output "configure_kubectl" {
  description = "Comando para configurar o kubectl"
  value       = "aws eks update-kubeconfig --region ${var.aws_region} --name ${module.eks.cluster_name}"
}

output "karpenter_controller_iam_role_arn" {
  description = "ARN da IAM Role da controller do Karpenter (null se enable_karpenter = false)"
  value       = try(module.karpenter[0].controller_iam_role_arn, null)
}

output "karpenter_node_instance_profile_name" {
  description = "Instance Profile a referenciar em EC2NodeClass.spec.instanceProfile (null se enable_karpenter = false)"
  value       = try(module.karpenter[0].node_instance_profile_name, null)
}

output "argocd_namespace" {
  description = "Namespace onde o Argo CD foi instalado (null se enable_argocd = false)"
  value       = try(module.argocd[0].namespace, null)
}

output "ecr_repository_urls" {
  description = "URL de cada repositório ECR, por serviço (null se create_ecr = false)"
  value       = try(module.ecr[0].repository_urls, null)
}

output "rds_endpoints" {
  description = "Host de cada instância RDS, por serviço"
  value       = module.rds.endpoints
}

output "database_urls" {
  description = "DATABASE_URL de cada serviço (use: terraform output -json database_urls)"
  value       = module.rds.database_urls
  sensitive   = true
}

output "dynamodb_table_name" {
  description = "AWS_DYNAMODB_TABLE do analytics-service"
  value       = module.dynamodb.table_name
}

output "sqs_queue_url" {
  description = "AWS_SQS_URL do evaluation-service e do analytics-service"
  value       = module.sqs.queue_url
}

output "sqs_dlq_url" {
  description = "URL da dead-letter queue"
  value       = module.sqs.dlq_url
}

output "evaluation_irsa_role_arn" {
  description = "Anotação eks.amazonaws.com/role-arn da ServiceAccount do evaluation-service"
  value       = module.iam.evaluation_irsa_role_arn
}

output "analytics_irsa_role_arn" {
  description = "Anotação eks.amazonaws.com/role-arn da ServiceAccount do analytics-service"
  value       = module.iam.analytics_irsa_role_arn
}

output "keda_irsa_role_arn" {
  description = "Anotação eks.amazonaws.com/role-arn da ServiceAccount keda-operator"
  value       = module.iam.keda_irsa_role_arn
}

output "ingress_load_balancer_command" {
  description = "Comando para ver o endereço do Load Balancer do Nginx Ingress"
  value       = "kubectl -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'"
}

output "domain" {
  description = "Domínio do ambiente"
  value       = local.enable_domain ? local.base_domain : null
}

output "api_url" {
  description = "Endereço público da API (Nginx Ingress com TLS do ACM)"
  value       = local.enable_domain ? "https://${module.dns[0].fqdns["api"]}" : null
}

output "certificate_arn" {
  description = "Certificado ACM usado pelo NLB do Nginx Ingress"
  value       = local.enable_domain ? module.acm[0].certificate_arn : null
}

output "route53_name_servers" {
  description = "Servidores DNS da zona (devem estar no registrador do domínio)"
  value       = local.enable_domain ? module.dns[0].name_servers : null
}

# Observabilidade
output "grafana_url" {
  description = "Endereço do Grafana (usuário admin)"
  value       = var.enable_monitoring ? (local.grafana_ingress ? "https://${local.grafana_host}" : "kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80  ->  http://localhost:3000") : null
}

output "grafana_admin_password" {
  description = "Senha do usuário admin do Grafana (terraform output -raw grafana_admin_password)"
  value       = var.enable_monitoring ? random_password.grafana_admin[0].result : null
  sensitive   = true
}

output "headlamp_url" {
  description = "Endereço do Headlamp"
  value       = var.enable_headlamp ? (local.headlamp_ingress ? "https://${local.headlamp_host}" : "kubectl -n headlamp port-forward svc/headlamp 8080:80  ->  http://localhost:8080") : null
}

output "headlamp_token_command" {
  description = "Comando que gera o token de login do Headlamp (válido por 8 horas)"
  value       = var.enable_headlamp ? "kubectl -n headlamp create token headlamp --duration=8h" : null
}

# Agenda e custo
output "scheduler_lambda" {
  description = "Lambda que liga/desliga. Ligar à mão: aws lambda invoke --function-name <nome> --payload '{\"action\":\"start\"}' --cli-binary-format raw-in-base64-out /dev/stdout"
  value       = var.enable_scheduler ? module.scheduler[0].lambda_function_name : null
}

output "database_iam_login" {
  description = "Como entrar nos bancos pela role (token IAM): host, banco e usuário de cada serviço"
  value = var.enable_rds_iam_auth ? {
    user      = var.rds_iam_db_user
    databases = { for k, host in module.rds.endpoints : k => { host = host, database = module.rds.database_names[k] } }
  } : null
}
