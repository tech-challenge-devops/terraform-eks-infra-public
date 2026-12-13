# Contribuindo: Git Flow

| Branch | Para que serve | Sai de | Volta para |
| --- | --- | --- | --- |
| `main` | produção; só recebe `release/*` e `hotfix/*` | | |
| `develop` | integração; é o que roda no ambiente dev | `main` | |
| `feature/<assunto>` | mudança nova | `develop` | PR para `develop` |
| `release/x.y.z` | congela uma versão e corrige detalhes finais | `develop` | PR para `main` (merge commit) |
| `hotfix/x.y.z` | correção urgente em produção | `main` | PR para `main` e depois para `develop` |

## Fluxo

1. **Feature**: `git checkout develop && git pull && git checkout -b feature/<assunto>`. Abra o PR para `develop`.
2. **Release**: `git checkout -b release/x.y.z develop`. Abra o PR para `main` com **merge commit** (não squash),
   crie a tag `vx.y.z` e depois abra um PR de `main` para `develop` para sincronizar.
3. **Hotfix**: `git checkout -b hotfix/x.y.z main`. PR para `main`, tag e PR de `main` para `develop`.

Regras: não envie nada direto para `main` nem para `develop`; todo PR passa pela CI; use mensagens de commit
em português, no imperativo, com prefixo (`feat:`, `fix:`, `docs:`, `chore:`).

## Módulo Terraform e ambientes

- Mudanças validadas em `develop` (a CI roda `fmt`, `init` e `validate`) são testadas no ambiente `dev`.
- A release em `main` recebe a tag `vx.y.z`; os ambientes `hml` e `prd` devem apontar para a **tag**
  (`?ref=vx.y.z`), nunca para a branch. O `dev` pode seguir `main` ou a branch em teste (`?ref=develop`).
- `terraform apply` é manual, pelo workflow de deploy do repositório de infraestrutura.
