# ---------------------------------------------------------------------------
# Agenda de liga/desliga e controle de custo (módulo terraform-eks-scheduler)
#   - Desliga à noite e liga de manhã (EventBridge Scheduler + Lambda).
#   - Desliga de dia se ficar sem tráfego no NLB do Ingress.
#   - Orçamento mensal por tag + alerta de anomalia (AWS Budgets / Cost Anomaly).
# O plano de controle do EKS, o NAT e o NLB continuam ligados (e cobrando).
# ---------------------------------------------------------------------------
module "scheduler" {
  count  = var.enable_scheduler ? 1 : 0
  source = "git::https://github.com/tech-challenge-devops/terraform-eks-scheduler-public.git?ref=main"

  name            = var.cluster_name
  cluster_name    = var.cluster_name
  node_group_name = split(":", module.eks.node_group_id)[1]

  node_min_size     = var.node_min_size
  node_desired_size = var.node_desired_size
  node_max_size     = var.node_max_size

  rds_instance_identifiers = [for k in keys(module.rds.endpoints) : "${var.cluster_name}-${k}"]

  stop_schedule  = var.scheduler_stop
  start_schedule = var.scheduler_start

  idle_stop_enabled       = var.scheduler_idle_stop
  idle_minutes            = var.scheduler_idle_minutes
  idle_load_balancer_tags = { Name = "${local.app_prefix}-ingress-nginx" }

  budget_monthly_usd = var.budget_monthly_usd
  budget_tag_key     = "Environment"
  budget_tag_value   = var.environment
  alert_emails       = var.alert_emails

  # A conta já tem o monitor de anomalias por serviço (limite de 1, criado pela AWS):
  # criar outro falha com "Limit exceeded on dimensional spend monitor creation".
  enable_anomaly_detection = var.enable_anomaly_detection

  tags = local.common_tags
}
