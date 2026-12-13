# ---------------------------------------------------------------------------
# Nome das instâncias EC2 do cluster: <cluster>-<tipo>-<ip>
# O EC2 não dá nome sozinho às instâncias do node group e do Karpenter (todas ficam
# sem nome ou com o mesmo nome). Uma Lambda, chamada pelo EventBridge quando a
# instância passa a "running", grava a tag Name com o IP privado e a tag PrivateIp.
# Ex.: tech-challenge-eks-dev-karpenter-10-0-49-96, tech-challenge-eks-dev-ng-10-0-12-7
# ---------------------------------------------------------------------------
variable "enable_instance_names" {
  description = "Nomeia as instâncias EC2 do cluster com o IP privado quando sobem"
  type        = bool
  default     = true
}

data "aws_region" "current" {}

data "archive_file" "instance_names" {
  count = var.enable_instance_names ? 1 : 0

  type        = "zip"
  source_file = "${path.module}/lambda/instance_names.py"
  output_path = "${path.module}/lambda/instance_names.zip"
}

data "aws_iam_policy_document" "instance_names_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "instance_names" {
  statement {
    sid       = "ReadInstances"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }

  statement {
    sid       = "TagInstances"
    actions   = ["ec2:CreateTags"]
    resources = ["arn:aws:ec2:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:instance/*"]
  }
}

resource "aws_iam_role" "instance_names" {
  count = var.enable_instance_names ? 1 : 0

  name               = "${var.cluster_name}-instance-names"
  assume_role_policy = data.aws_iam_policy_document.instance_names_assume.json
  tags               = local.common_tags
}

resource "aws_iam_role_policy" "instance_names" {
  count = var.enable_instance_names ? 1 : 0

  name   = "instance-names"
  role   = aws_iam_role.instance_names[0].id
  policy = data.aws_iam_policy_document.instance_names.json
}

resource "aws_iam_role_policy_attachment" "instance_names_logs" {
  count = var.enable_instance_names ? 1 : 0

  role       = aws_iam_role.instance_names[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_lambda_function" "instance_names" {
  count = var.enable_instance_names ? 1 : 0

  function_name    = "${var.cluster_name}-instance-names"
  role             = aws_iam_role.instance_names[0].arn
  runtime          = "python3.12"
  handler          = "instance_names.handler"
  filename         = data.archive_file.instance_names[0].output_path
  source_code_hash = data.archive_file.instance_names[0].output_base64sha256
  timeout          = 30
  memory_size      = 128
  architectures    = ["arm64"]

  environment {
    variables = { CLUSTER_NAME = var.cluster_name }
  }

  tags = local.common_tags
}

resource "aws_cloudwatch_event_rule" "instance_running" {
  count = var.enable_instance_names ? 1 : 0

  name        = "${var.cluster_name}-instance-running"
  description = "Instância EC2 em running: nomear com o IP"
  event_pattern = jsonencode({
    source        = ["aws.ec2"]
    "detail-type" = ["EC2 Instance State-change Notification"]
    detail        = { state = ["running"] }
  })

  tags = local.common_tags
}

resource "aws_cloudwatch_event_target" "instance_names" {
  count = var.enable_instance_names ? 1 : 0

  rule = aws_cloudwatch_event_rule.instance_running[0].name
  arn  = aws_lambda_function.instance_names[0].arn
}

resource "aws_lambda_permission" "instance_names" {
  count = var.enable_instance_names ? 1 : 0

  statement_id  = "AllowEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.instance_names[0].function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.instance_running[0].arn
}

# Nomeia as instâncias que já existem (roda de novo quando a Lambda muda).
resource "aws_lambda_invocation" "instance_names_backfill" {
  count = var.enable_instance_names ? 1 : 0

  function_name = aws_lambda_function.instance_names[0].function_name
  input         = jsonencode({ action = "backfill" })

  triggers = { code = data.archive_file.instance_names[0].output_base64sha256 }

  depends_on = [aws_iam_role_policy.instance_names]
}

output "instance_names_lambda" {
  description = "Lambda que nomeia as instâncias (nome: <cluster>-<tipo>-<ip>)"
  value       = var.enable_instance_names ? aws_lambda_function.instance_names[0].function_name : null
}
