variable "aws_region" {
  description = "Região AWS de deploy"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Nome do projeto, usado como prefixo dos recursos"
  type        = string
  default     = "tech-challenge"
}

variable "environment" {
  description = "Nome do ambiente (dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "vpc_cidr" {
  description = "CIDR block da VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Quantidade de Availability Zones a utilizar (mínimo 2)"
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2
    error_message = "É necessário utilizar no mínimo 2 Availability Zones."
  }
}

variable "single_nat_gateway" {
  description = "Se true, cria um único NAT Gateway compartilhado (menor custo, menor resiliência). Se false, cria um NAT Gateway por AZ."
  type        = bool
  default     = false
}

variable "cluster_name" {
  description = "Nome do cluster EKS"
  type        = string
  default     = "tech-challenge-eks-dev"
}

variable "kubernetes_version" {
  description = "Versão do Kubernetes para o cluster EKS"
  type        = string
  default     = "1.36"
}

variable "node_ami_type" {
  description = "AMI dos nós: AL2023_ARM_64_STANDARD para Graviton (padrão) ou AL2023_X86_64_STANDARD para tipos x86"
  type        = string
  default     = "AL2023_ARM_64_STANDARD"
}

variable "node_instance_types" {
  description = "Tipos de instância EC2 do Managed Node Group (nós on-demand: sistema, observabilidade e complementos)"
  type        = list(string)
  default     = ["t4g.medium"]
}

variable "node_desired_size" {
  description = "Quantidade desejada de nós no node group"
  type        = number
  default     = 2
}

variable "node_min_size" {
  description = "Quantidade mínima de nós no node group"
  type        = number
  default     = 2
}

variable "node_max_size" {
  description = "Quantidade máxima de nós no node group"
  type        = number
  default     = 4
}

variable "node_capacity_type" {
  description = "Tipo de capacidade do Managed Node Group. ON_DEMAND: sistema e observabilidade; os apps rodam em Spot pelo Karpenter"
  type        = string
  default     = "ON_DEMAND"
}

variable "enable_karpenter" {
  description = "Instala o Karpenter (autoscaling de nós) no cluster"
  type        = bool
  default     = true
}

variable "enable_argocd" {
  description = "Instala o Argo CD (GitOps) no cluster"
  type        = bool
  default     = true
}

variable "argocd_ha_enabled" {
  description = "Habilita modo de alta disponibilidade do Argo CD (recomendado para prd)"
  type        = bool
  default     = false
}

variable "rds_instance_class" {
  description = "Classe das instâncias RDS PostgreSQL"
  type        = string
  default     = "db.t4g.micro"
}

variable "rds_multi_az" {
  description = "Cria réplica Multi-AZ nas instâncias RDS"
  type        = bool
  default     = false
}

variable "rds_deletion_protection" {
  description = "Protege as instâncias RDS contra exclusão (e tira snapshot final ao destruir)"
  type        = bool
  default     = false
}

variable "create_ecr" {
  description = "Cria os repositórios ECR neste ambiente (o ECR é por conta: habilite em um só ambiente)"
  type        = bool
  default     = true
}

variable "app_name" {
  description = "Prefixo dos recursos da aplicação (DynamoDB, SQS, IAM)"
  type        = string
  default     = "togglemaster"
}


variable "create_keda_role" {
  description = "Cria a role IRSA do operador do KEDA (escala o analytics-service pela fila)"
  type        = bool
  default     = true
}

variable "cluster_admin_principal_arns" {
  description = "ARNs de usuários/roles IAM existentes com acesso admin ao cluster (EKS Access Entries). Quem roda o terraform apply que cria o cluster já é admin e é ignorado aqui."
  type        = list(string)
  default = [
    # Usuário do GitHub Actions / Terraform na conta <ACCOUNT_ID>
    "arn:aws:iam::<ACCOUNT_ID>:user/monitor-terraform-github",
    # Usuário que roda o terraform apply pelo GitHub Actions (cria o cluster)
    "arn:aws:iam::<ACCOUNT_ID>:user/monitor-terraform-github-eks",
    # Login SSO (AdministratorAccess) do administrador. Os Access Entries pedem o ARN
    # exato da role (aws iam get-role), com o caminho aws-reserved/sso.amazonaws.com;
    # sem o caminho o EKS responde "invalid principal".
    "arn:aws:iam::<ACCOUNT_ID>:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_AdministratorAccess_<SUFIXO>",
  ]
}

variable "enable_metrics_server" {
  description = "Instala o Metrics Server (necessário para o HPA)"
  type        = bool
  default     = true
}

variable "metrics_server_chart_version" {
  description = "Versão do chart metrics-server"
  type        = string
  default     = "3.14.0"
}

variable "enable_ingress_nginx" {
  description = "Instala o Nginx Ingress Controller (cria um NLB)"
  type        = bool
  default     = true
}

variable "ingress_nginx_chart_version" {
  description = "Versão do chart ingress-nginx"
  type        = string
  default     = "4.15.1"
}

variable "enable_keda" {
  description = "Instala o KEDA (escala o analytics-service pela fila SQS)"
  type        = bool
  default     = true
}

variable "keda_chart_version" {
  description = "Versão do chart keda"
  type        = string
  default     = "2.21.1"
}

# Domínio
variable "enable_domain" {
  description = "Publica o Ingress no domínio (Route 53 + certificado ACM). Exige a zona pública em domain_zone_name na conta."
  type        = bool
  default     = true
}

variable "domain_zone_name" {
  description = "Zona pública do Route 53"
  type        = string
  default     = "techchallenge.cloud"
}

variable "domain_subdomain" {
  description = "Subdomínio do ambiente dentro da zona (vazio usa o domínio raiz)"
  type        = string
  default     = "dev"
}

variable "api_subdomain" {
  description = "Nome do registro da API dentro do domínio do ambiente"
  type        = string
  default     = "api"
}

variable "karpenter_version" {
  description = "Versão do chart do Karpenter. O Kubernetes 1.36 exige 1.13 ou mais nova (karpenter.sh/docs/upgrading/compatibility)."
  type        = string
  default     = "1.15.3"
}

variable "aws_account_id" {
  description = "Conta AWS onde o ambiente é criado. O plan/apply para se as credenciais forem de outra conta."
  type        = string
  default     = "<ACCOUNT_ID>"
}

variable "cost_center" {
  description = "Centro de custo da tag CostCenter, aplicada a todos os recursos"
  type        = string
  default     = "tech-challenge"
}

# Observabilidade
variable "enable_monitoring" {
  description = "Instala Prometheus + Grafana (e Loki/Alloy se enable_loki). Usa a namespace monitoring."
  type        = bool
  default     = true
}

variable "enable_loki" {
  description = "Instala Loki + Alloy para centralizar os logs dos pods (só vale com enable_monitoring)"
  type        = bool
  default     = true
}

variable "enable_headlamp" {
  description = "Instala o Headlamp, painel web do cluster (login por token)"
  type        = bool
  default     = true
}

variable "kube_prometheus_stack_chart_version" {
  description = "Versão do chart kube-prometheus-stack"
  type        = string
  default     = "94.5.0"
}

variable "loki_chart_version" {
  description = "Versão do chart loki"
  type        = string
  default     = "7.7.0"
}

variable "alloy_chart_version" {
  description = "Versão do chart alloy"
  type        = string
  default     = "1.16.0"
}

variable "headlamp_chart_version" {
  description = "Versão do chart headlamp"
  type        = string
  default     = "0.46.0"
}

variable "admin_allowed_cidrs" {
  description = "IPs públicos (CIDR, ex.: 203.0.113.10/32) que podem abrir o Grafana e o Headlamp. Vazio = sem Ingress (só port-forward). Não aceita 0.0.0.0/0."
  type        = list(string)
  default     = [] # defina o seu IP (ex.: ["SEU_IP/32"]) em terraform.tfvars, que não é versionado

  validation {
    condition     = alltrue([for c in var.admin_allowed_cidrs : can(cidrnetmask(c)) && !startswith(c, "0.0.0.0/") && !startswith(c, "10.") && !startswith(c, "192.168.") && !startswith(c, "172.")])
    error_message = "Use CIDRs IPv4 públicos (ex.: 203.0.113.10/32). Não use 0.0.0.0/0 nem endereços privados (192.168.x.x, 10.x, 172.x): o NLB só enxerga o IP público da sua rede."
  }
}

# Agenda e custo
variable "enable_scheduler" {
  description = "Liga o módulo de agenda: desliga o cluster à noite e quando ocioso, liga de manhã"
  type        = bool
  default     = true
}

variable "scheduler_stop" {
  description = "Quando desligar (EventBridge Scheduler, fuso America/Sao_Paulo)"
  type        = string
  default     = "cron(0 0 * * ? *)"
}

variable "scheduler_start" {
  description = "Quando ligar"
  type        = string
  default     = "cron(0 8 * * ? *)"
}

variable "scheduler_idle_stop" {
  description = "Desliga também de dia quando o cluster fica sem uso"
  type        = bool
  default     = true
}

variable "scheduler_idle_minutes" {
  description = "Minutos sem tráfego no NLB para considerar o cluster ocioso"
  type        = number
  default     = 60
}

variable "budget_monthly_usd" {
  description = "Orçamento mensal do ambiente em USD (0 = sem orçamento). Alerta em 80%, 100% e na previsão acima de 100%."
  type        = number
  default     = 30
}

variable "alert_emails" {
  description = "E-mails dos alertas de custo (orçamento e anomalias). Vazio = sem alertas."
  type        = list(string)
  default     = [] # defina os e-mails em terraform.tfvars, que não é versionado
}

variable "enable_anomaly_detection" {
  description = "Cria um monitor próprio do Cost Anomaly Detection. Deixe false se a conta já tem o monitor padrão por serviço (a AWS permite só um)."
  type        = bool
  default     = false
}

variable "enable_rds_iam_auth" {
  description = "Login nos bancos por token IAM (sem senha): habilita nas instâncias e cria o usuário rds_iam_db_user em cada banco por um Job no cluster"
  type        = bool
  default     = true
}

variable "rds_iam_db_user" {
  description = "Usuário do banco que aceita o token IAM. O acesso é decidido pela permissão rds-db:connect, não pelo nome."
  type        = string
  default     = "iam_admin"
}
