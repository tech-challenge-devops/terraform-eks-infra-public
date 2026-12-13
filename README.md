# terraform-eks-infra

Repositório raiz que orquestra o provisionamento de um cluster Amazon EKS,
consumindo módulos versionados em repositórios separados da org
[tech-challenge-devops](https://github.com/tech-challenge-devops):

- [`terraform-eks-vpc`](https://github.com/tech-challenge-devops/terraform-eks-vpc-public) — rede (VPC, subnets, NAT).
- [`terraform-eks-cluster`](https://github.com/tech-challenge-devops/terraform-eks-cluster-public) — cluster EKS, IAM, IRSA, node group.
- [`terraform-eks-karpenter`](https://github.com/tech-challenge-devops/terraform-eks-karpenter-public) — autoscaling de nós (opcional, `enable_karpenter`).
- [`terraform-eks-argocd`](https://github.com/tech-challenge-devops/terraform-eks-argocd-public) — GitOps (opcional, `enable_argocd`).
- [`terraform-eks-ecr`](https://github.com/tech-challenge-devops/terraform-eks-ecr-public) — repositórios ECR dos 5 microsserviços.
- [`terraform-eks-rds`](https://github.com/tech-challenge-devops/terraform-eks-rds-public) — 3 instâncias RDS PostgreSQL (auth, flag, targeting), acessíveis só pelo cluster.
- [`terraform-eks-dynamodb`](https://github.com/tech-challenge-devops/terraform-eks-dynamodb-public) — tabela de eventos do analytics-service.
- [`terraform-eks-sqs`](https://github.com/tech-challenge-devops/terraform-eks-sqs-public) — fila de eventos (evaluation → analytics), com DLQ.
- [`terraform-eks-iam`](https://github.com/tech-challenge-devops/terraform-eks-iam-public) — roles IRSA dos pods (evaluation, analytics, KEDA) e acesso de admin ao cluster.

O backend remoto (S3 + DynamoDB) de cada ambiente é criado pelo
[`terraform-eks-bootstrap`](https://github.com/tech-challenge-devops/terraform-eks-bootstrap-public).

## Arquitetura

![Arquitetura do ToggleMaster na AWS](docs/togglemaster-aws.png)

Fonte editável no draw.io: [`docs/togglemaster-aws.drawio`](docs/togglemaster-aws.drawio).

## Estrutura

```
environments/
  dev/    # acompanha a branch main dos módulos (ref=main)
  hml/    # fixa uma tag estável (ref=v1.0.0)
  prd/    # fixa a mesma tag validada em hml (ref=v1.0.0)
.github/workflows/   # CI: fmt, validate, tflint, checkov
```

Cada ambiente é uma configuração raiz independente, com seu próprio state
remoto (bucket/tabela dedicados, criados pelo `terraform-eks-bootstrap`).

## Pré-requisitos

- AWS CLI configurada com permissões para IAM, EC2, VPC e EKS (`aws configure`)
- Terraform >= 1.5.0
- kubectl
- helm

## Estratégia de versionamento dos módulos

- **dev** aponta para `ref=main` dos módulos — recebe mudanças assim que
  mergeadas, para teste rápido.
- **hml** e **prd** apontam para a mesma tag semântica pinada (ex.: `v1.0.0`)
  — o que passou em hml é exatamente o que vai para prd. Ao evoluir
  `terraform-eks-vpc`/`terraform-eks-cluster`, publique uma nova tag e
  atualize o `ref` em `environments/hml/main.tf` e
  `environments/prd/main.tf` de forma deliberada (nunca aponte prd para
  `main`).

## Uso

```bash
cd environments/dev   # ou hml / prd

cp backend.hcl.example backend.hcl
# o bucket/tabela são os criados pelo terraform-eks-bootstrap do mesmo ambiente

terraform init -backend-config=backend.hcl
terraform plan
terraform apply -target=module.vpc -target=module.eks   # 1ª vez: rede e cluster
terraform apply
```

Os valores padrão ficam em `variables.tf` de cada ambiente; para mudar algum,
crie um `terraform.tfvars` (ignorado pelo git) ou passe `-var`.

### Conta AWS e acesso

- O provider só aceita a conta **<ACCOUNT_ID>** (`aws_account_id`,
  `allowed_account_ids`): com credenciais de outra conta, o `plan` para antes
  de criar qualquer coisa.
- O usuário `arn:aws:iam::<ACCOUNT_ID>:user/monitor-terraform-github` é
  admin do cluster (`cluster_admin_principal_arns`, via EKS Access Entry).
  Quem roda o apply que cria o cluster já recebe esse acesso do próprio EKS, então
  o Terraform não cria uma segunda entry para ele.
- As permissões AWS desse usuário são dadas no IAM, fora do Terraform; a
  política de referência está em [`docs/iam-terraform-policy.json`](docs/iam-terraform-policy.json).

Após o apply:

```bash
aws eks update-kubeconfig --region <aws_region> --name <cluster_name>
kubectl get nodes
```

## Recursos da aplicação (ECR, RDS, DynamoDB, SQS, IAM)

Após o apply, as "strings de conexão" dos microsserviços:

```bash
terraform output ecr_repository_urls        # image: dos Deployments (só no ambiente com create_ecr = true)
terraform output -json database_urls        # DATABASE_URL de auth, flag e targeting (Secrets)
terraform output dynamodb_table_name        # AWS_DYNAMODB_TABLE do analytics-service
terraform output sqs_queue_url              # AWS_SQS_URL do evaluation e do analytics
terraform output evaluation_irsa_role_arn   # anotação da ServiceAccount do evaluation-service
terraform output analytics_irsa_role_arn    # anotação da ServiceAccount do analytics-service
terraform output keda_irsa_role_arn         # anotação da ServiceAccount keda-operator
```

O ECR é por conta, não por ambiente: `create_ecr` vem `true` só em dev, e as
imagens são promovidas para hml/prd por tag. As roles IRSA confiam nas
ServiceAccounts `evaluation/evaluation-service`, `analytics/analytics-service` e
`keda/keda-operator` (os mesmos namespaces dos manifestos `k8s/` de cada
serviço): com elas os pods acessam SQS e DynamoDB sem access keys.

## Add-ons do cluster

`addons.tf` instala por Helm, em cada ambiente:

| Add-on | Para quê | Variável |
| --- | --- | --- |
| Metrics Server | Métricas de CPU para o HPA | `enable_metrics_server` |
| Nginx Ingress Controller | Um NLB público para todos os serviços (`ingressClassName: nginx`) | `enable_ingress_nginx` |
| KEDA | Escala o analytics-service pela fila SQS (`k8s/keda/` do serviço) | `enable_keda` |

Endereço do Load Balancer, depois do apply:

```bash
kubectl -n ingress-nginx get svc ingress-nginx-controller \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
```

O RDS não cria as tabelas: rode o `db/init.sql` de cada serviço por um `Job`
do Kubernetes dentro do cluster (as instâncias ficam em subnet privada).
`rds_multi_az` e `rds_deletion_protection` vêm `true` só em `environments/prd`.

## Graviton (arm64)

Os nós usam instâncias **Graviton** (`t4g.medium`, AMI `AL2023_ARM_64_STANDARD`) e o
RDS usa `db.t4g.micro`: custo menor que as equivalentes x86 (t3). Consequências:

- As imagens dos serviços precisam ser `linux/arm64` (os workflows `docker.yml`
  dos 5 serviços já constroem assim). Imagem só amd64 não sobe nos nós.
- No Karpenter, use o `nodepool.yaml.example` atualizado (`arch: arm64` e famílias
  `c6g/c7g/m6g/m7g/r6g/r7g/t4g`).
- Para voltar ao x86: `node_instance_types = ["t3.medium"]` e
  `node_ami_type = "AL2023_X86_64_STANDARD"`.
- Trocar o tipo ou a AMI num ambiente que já existe **recria o node group**
  (os pods ficam fora do ar por alguns minutos).

## Observabilidade (Grafana, Prometheus, Loki e Headlamp)

Opcional, controlada por variáveis (ligada no `dev`, desligada em `hml` e `prd`):

| Variável            | O que instala                                                        |
| ------------------- | -------------------------------------------------------------------- |
| `enable_monitoring` | Prometheus + Grafana (`kube-prometheus-stack`) na namespace `monitoring` |
| `enable_loki`       | Loki + Alloy: logs de todos os pods, consultados no Grafana (Explore) |
| `enable_headlamp`   | Headlamp, painel web do cluster (namespace `headlamp`)               |

Com o domínio ligado **e** `admin_allowed_cidrs` preenchido, saem pelo mesmo
NLB/certificado do Ingress:
`https://grafana.dev.techchallenge.cloud` e `https://headlamp.dev.techchallenge.cloud`.
O Nginx recusa (403) qualquer IP fora da lista; a API dos serviços continua pública.

**Restrição por IP.** Descubra o IP **público** da sua rede (em qualquer computador
dela, abra <https://ifconfig.me/ip>; o `192.168.x.x` do `ipconfig` é privado e não
serve) e coloque no secret `TFVARS_DEV` (ou `terraform.tfvars`):

```hcl
admin_allowed_cidrs = ["203.0.113.10/32"] # todos os computadores da mesma rede saem por esse IP
```

Todos os aparelhos da casa compartilham o mesmo IP público, então um `/32` basta.
Provedores residenciais costumam trocar o IP (ao reiniciar o roteador): se perder o
acesso, atualize o valor e rode o apply de novo. Sem nenhum IP na lista, o Ingress
não é criado e o acesso é só por `kubectl port-forward`. O Ingress usa
`externalTrafficPolicy: Local` no Nginx para preservar o IP real do cliente.

- **Grafana**: usuário `admin`; senha gerada pelo Terraform:
  `terraform output -raw grafana_admin_password`. Já vem com painéis de nós, pods,
  namespaces e a fonte de dados Loki.
- **Headlamp**: login por token. `kubectl -n headlamp create token headlamp --duration=8h`
  (o token tem acesso de administrador: não compartilhe).
- Sem domínio, use `kubectl port-forward` (veja os outputs `grafana_url` e `headlamp_url`).
- Sem disco persistente: métricas ficam 3 dias e logs 72 h, e somem se o pod reiniciar.
  Para guardar histórico, ligue volumes (EBS CSI) e aumente a retenção.
- Mesmo com a lista de IPs, o login continua exigido (senha do Grafana, token do Headlamp).

## Agenda (liga/desliga) e custo

O módulo `terraform-eks-scheduler` (`enable_scheduler`, ligado só no `dev`):

- **desliga todo dia à meia-noite** (00h) e **liga às 8h**: zera o node group, encerra os
  nós do Karpenter e para os RDS;
- **desliga de dia** se o NLB do Ingress ficar `scheduler_idle_minutes` (60) sem tráfego;
- com `budget_monthly_usd` e `alert_emails` (no `TFVARS_DEV`), cria um **orçamento mensal por tag
  `Environment`** na AWS, com alerta por e-mail em 80 %, 100 % e na **previsão** do mês, e o
  Cost Anomaly Detection. A tag precisa estar ativada em Billing > Cost allocation tags.

O plano de controle do EKS, o NAT e o NLB continuam cobrando com o cluster desligado, e o cluster
**não liga sozinho** ao ser acessado. Para ligar na hora, rode o comando do output `scheduler_lambda`
(com `{"action":"start"}`). Detalhes no README do módulo.

## Redis (ElastiCache)

O `evaluation-service` usa Redis como cache. O módulo `terraform-eks-redis` (`enable_redis`, ligado no `dev`)
cria um nó `cache.t4g.micro` (Graviton) nas subnets privadas, acessível só pelo Security Group do cluster.
O output `redis_url` é o valor de `REDIS_URL` do evaluation (coloque no secret `K8S_SECRET_ENV`).
O ElastiCache não pode ser parado: ele continua cobrando (cerca de US$ 12/mês) com o cluster desligado
pela agenda. Para um período longo sem uso, use `enable_redis = false`.

## Domínio (`techchallenge.cloud`)

`dns.tf` publica o Nginx Ingress no domínio, com HTTPS:

| Ambiente | API |
| --- | --- |
| dev | `https://api.dev.techchallenge.cloud` |
| hml | `https://api.hml.techchallenge.cloud` |
| prd | `https://api.techchallenge.cloud` |

- [`terraform-eks-acm`](https://github.com/tech-challenge-devops/terraform-eks-acm-public)
  emite o certificado `<ambiente>.techchallenge.cloud` + `*.<ambiente>.techchallenge.cloud`,
  validado por DNS. O NLB encerra o TLS na porta 443 com ele e entrega HTTP ao
  Nginx.
- [`terraform-eks-dns`](https://github.com/tech-challenge-devops/terraform-eks-dns-public)
  cria `api.<ambiente>` e o curinga `*.<ambiente>` apontando para o NLB. Um
  serviço novo com subdomínio próprio só precisa de um Ingress com `host`.
- Os serviços continuam com os caminhos de antes: `/auth`, `/flags`,
  `/rules`, `/evaluate` e `/analytics` em `https://api.<ambiente>.techchallenge.cloud`.
  Entre si, conversam pelo DNS interno do cluster
  (`http://auth-service.auth.svc.cluster.local`), sem sair pela internet.

A zona pública `techchallenge.cloud` precisa existir no Route 53 da conta (a
AWS cria uma ao registrar o domínio por lá). Ela é lida, não criada: o destroy
de um ambiente apaga só os registros e o certificado dele. Para subir sem
domínio, use `enable_domain = false`.

## Tags e custos

Todo recurso criado recebe as mesmas tags, para rastrear e somar o custo por
projeto, ambiente e componente:

| Tag | Valor | Origem |
| --- | --- | --- |
| `Project` | `tech-challenge` | `project_name` |
| `Application` | `togglemaster` | `app_name` |
| `Environment` | `dev`, `hml` ou `prd` | `environment` |
| `CostCenter` | `tech-challenge` | `cost_center` |
| `ManagedBy` | `terraform` | fixo |
| `Repository` | `terraform-eks-infra` | fixo |
| `Module` | `terraform-eks-<módulo>` | cada módulo |
| `Component` | `network`, `eks`, `database`, `queue`... | cada módulo |
| `Name` | nome do recurso | cada módulo |

O provider aplica as tags comuns (`default_tags`) e cada módulo acrescenta
`Module`, `Component` e `Name`. O Load Balancer do Nginx Ingress, criado pelo
Kubernetes, recebe as tags por annotation (`addons.tf`); já as instâncias do
Karpenter ganham as tags no `EC2NodeClass` (veja o exemplo no
`terraform-eks-karpenter`).

**Para ver o custo:** em *Billing → Cost allocation tags*, ative `Project`,
`Application`, `Environment`, `CostCenter`, `Component` e `Module` (leva até
24 horas para aparecerem). Depois, no Cost Explorer, agrupe por *Tag*.

## Karpenter e Argo CD

Habilitados por padrão (`enable_karpenter = true`, `enable_argocd = true` nos
`variables.tf`) — desligue passando `false` se ainda não quiser
instalá-los num ambiente.

Como os providers `kubernetes`/`helm` (em `providers.tf`) são configurados a
partir dos outputs de `module.eks` (que só existem depois de criado), **o
primeiro `terraform apply` de um ambiente novo pode precisar rodar duas
vezes**: a primeira cria VPC + cluster, a segunda instala Karpenter/Argo CD
neles. Isso é uma limitação conhecida do Terraform ao configurar providers a
partir de recursos da própria configuração, não um bug deste repositório.

Depois que o Argo CD e o Karpenter estiverem de pé:

- Aplique os manifests de `terraform-eks-karpenter/manifests/*.yaml.example`
  (`EC2NodeClass`/`NodePool`) substituindo os placeholders pelos outputs
  `karpenter_node_instance_profile_name` etc.
- Aplique `terraform-eks-argocd/manifests/app-of-apps.yaml.example` apontando
  para o seu repositório de GitOps, para o Argo CD passar a gerenciar as
  demais aplicações.

`argocd_ha_enabled` já vem `true` em `environments/prd` e `false` em
`dev`/`hml`.

## Deploy e destroy pelo GitHub Actions

`.github/workflows/terraform-deploy.yml` roda manualmente (Actions → *Terraform
(plan / apply / destroy)* → *Run workflow*), escolhendo o ambiente e a ação:

| Ação | O que faz |
| --- | --- |
| `plan` | `terraform plan` do ambiente |
| `apply` | cria rede e cluster primeiro (`-target`) e depois o resto |
| `destroy` | apaga os nós do Karpenter e Load Balancers criados fora do Terraform e roda `terraform destroy` |

O destroy só roda se o campo de confirmação for `destroy-<ambiente>`
(ex.: `destroy-dev`). Em prd, marque *disable_protection* para desligar antes o
deletion protection do RDS e do DynamoDB. O bucket de state não é apagado:
isso fica no workflow do [`terraform-eks-bootstrap`](https://github.com/tech-challenge-devops/terraform-eks-bootstrap-public),
depois de destruir os ambientes.

Secrets: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` (e `AWS_SESSION_TOKEN` no
AWS Academy), `GH_MODULES_TOKEN` e, opcionalmente, `TFVARS_DEV`, `TFVARS_HML`
e `TFVARS_PRD` com o conteúdo de um `terraform.tfvars`. Cada execução usa o
GitHub Environment do ambiente; em *Settings → Environments* dá para exigir
aprovação antes de rodar.

Pela linha de comando, o destroy de um ambiente é:

```bash
cd environments/dev && terraform destroy
```

## CI (GitHub Actions)

`.github/workflows/terraform-ci.yml` roda em PRs e pushes para `main`:

- `terraform fmt -check -recursive`
- `terraform init -backend=false` + `terraform validate` para cada ambiente
  (`environments/dev`, `hml`, `prd`)
- `tflint`
- `checkov` (scan de segurança, `soft_fail: true` por enquanto)

Nenhum job de `terraform plan`/`apply` contra a AWS está incluído por padrão
— apenas validação estática, sem credenciais AWS.

### Secret necessário: `GH_MODULES_TOKEN`

Todos os módulos (`terraform-eks-vpc`, `-cluster`, `-karpenter`, `-argocd`,
`-ecr`, `-rds`, `-dynamodb`, `-sqs` e `-iam`) são repositórios **privados** da
org `tech-challenge-devops`; `terraform-eks-acm` e `terraform-eks-dns` são
privados da conta `IKauedev`, então o token precisa ler os dois donos. O `GITHUB_TOKEN` padrão
do Actions não alcança outros repositórios da organização, então o job
`validate` usa um Personal Access Token para autenticar o `git clone` dos
módulos:

1. Crie um PAT (fine-grained, com acesso de leitura aos 11 repositórios de
   módulo acima, ou um classic PAT com escopo `repo`).
2. Cadastre-o como secret `GH_MODULES_TOKEN` — em cada repositório, ou uma
   única vez como *organization secret* compartilhado pelos repositórios da
   `tech-challenge-devops`.

## Notas

- `terraform.tfvars` e `backend.hcl` não devem ser versionados com valores
  sensíveis específicos do ambiente (já ignorados em `.gitignore`).
