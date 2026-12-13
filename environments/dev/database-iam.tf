# ---------------------------------------------------------------------------
# Login nos bancos pela role (token IAM), sem senha
#   - O módulo rds habilita a autenticação IAM nas instâncias.
#   - Um Job dentro do cluster (as instâncias são privadas) cria, em cada banco,
#     o usuário var.rds_iam_db_user (administrador) e o usuário <serviço>_app de
#     cada serviço, ambos com GRANT rds_iam. Quem tem a permissão
#     rds-db:connect (a role AdministratorAccess já tem) entra com um token.
# O Job é idempotente: pode rodar de novo sem efeito colateral.
# ---------------------------------------------------------------------------
locals {
  rds_iam_enabled = var.enable_rds_iam_auth

  rds_iam_targets = join("\n", [
    for k, host in module.rds.endpoints : "${k} ${host} ${module.rds.database_names[k]}"
  ])
}

resource "kubernetes_namespace_v1" "database_setup" {
  count = local.rds_iam_enabled ? 1 : 0

  metadata {
    name   = "database-setup"
    labels = merge(local.common_tags, { "app.kubernetes.io/part-of" = "banco-de-dados" })
  }

  depends_on = [module.eks]
}

resource "kubernetes_secret_v1" "rds_master" {
  count = local.rds_iam_enabled ? 1 : 0

  metadata {
    name      = "rds-master"
    namespace = kubernetes_namespace_v1.database_setup[0].metadata[0].name
  }

  # Uma chave por serviço, com a senha do usuário administrador da instância.
  data = module.rds.passwords
}

resource "kubernetes_job_v1" "rds_iam_user" {
  count = local.rds_iam_enabled ? 1 : 0

  metadata {
    # O sufixo muda quando entra ou sai um banco, para o Job rodar de novo.
    name      = "rds-iam-user-${substr(sha1("v2-${join(",", sort(keys(module.rds.endpoints)))}"), 0, 6)}"
    namespace = kubernetes_namespace_v1.database_setup[0].metadata[0].name
  }

  spec {
    backoff_limit = 3

    template {
      metadata {
        labels = { app = "rds-iam-user" }
      }

      spec {
        restart_policy = "Never"

        container {
          name  = "psql"
          image = "public.ecr.aws/docker/library/postgres:16-alpine"

          command = ["sh", "-c", <<-SCRIPT
            set -eu
            echo "$TARGETS" | while read -r svc host db; do
              [ -n "$svc" ] || continue
              export PGPASSWORD="$(cat /secrets/$svc)"
              echo "== $svc ($host/$db)"
              n=0
              until {
                psql "host=$host port=5432 dbname=$db user=$MASTER_USER sslmode=require connect_timeout=10" \
                  -v ON_ERROR_STOP=1 -v u="$IAM_USER" -v d="$db" <<'SQL'
            SELECT format('CREATE ROLE %I WITH LOGIN', :'u') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'u') \gexec
            GRANT rds_iam TO :"u";
            GRANT ALL PRIVILEGES ON DATABASE :"d" TO :"u";
            GRANT ALL ON SCHEMA public TO :"u";
            GRANT ALL ON ALL TABLES IN SCHEMA public TO :"u";
            GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO :"u";
            ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO :"u";
            ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO :"u";
            SQL
                # Usuário do próprio serviço (<serviço>_app): só entra neste banco, por token IAM.
                psql "host=$host port=5432 dbname=$db user=$MASTER_USER sslmode=require connect_timeout=10" \
                  -v ON_ERROR_STOP=1 -v u="$${svc}_app" -v d="$db" <<'SQL'
            SELECT format('CREATE ROLE %I WITH LOGIN', :'u') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'u') \gexec
            GRANT rds_iam TO :"u";
            GRANT CONNECT ON DATABASE :"d" TO :"u";
            GRANT USAGE, CREATE ON SCHEMA public TO :"u";
            GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO :"u";
            GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO :"u";
            ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO :"u";
            ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO :"u";
            SQL
              }
              do
                n=$((n+1))
                [ "$n" -lt 20 ] || { echo "sem sucesso em $svc"; exit 1; }
                echo "tentativa $n falhou; aguardando 15s"
                sleep 15
              done
            done
            echo "usuários IAM prontos em todos os bancos"
          SCRIPT
          ]

          env {
            name  = "TARGETS"
            value = local.rds_iam_targets
          }
          env {
            name  = "MASTER_USER"
            value = module.rds.master_username
          }
          env {
            name  = "IAM_USER"
            value = var.rds_iam_db_user
          }

          volume_mount {
            name       = "secrets"
            mount_path = "/secrets"
            read_only  = true
          }

          resources {
            requests = { cpu = "20m", memory = "32Mi" }
            limits   = { memory = "128Mi" }
          }
        }

        volume {
          name = "secrets"
          secret {
            secret_name = kubernetes_secret_v1.rds_master[0].metadata[0].name
          }
        }
      }
    }
  }

  wait_for_completion = true

  timeouts {
    create = "15m"
    update = "15m"
  }

  depends_on = [module.rds]
}

# Usuário e permissão de cada serviço: a role IRSA <prefixo>-<serviço>-service só tem
# rds-db:connect no usuário <serviço>_app do banco dele (módulo terraform-eks-iam).
output "service_database_iam_login" {
  description = "Por serviço: host, banco, usuário e role para o login por token IAM (vai no ConfigMap DB_HOST/DB_NAME/DB_USER e na ServiceAccount)"
  value = local.rds_iam_enabled ? {
    for k, host in module.rds.endpoints : k => {
      host     = host
      database = module.rds.database_names[k]
      user     = "${k}_app"
      role_arn = module.iam.service_irsa_role_arns[k]
    }
  } : null
}
