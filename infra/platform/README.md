# Plataforma AWS compartilhada

Esta raiz gerencia o EKS `fiap-shared` na conta TWM `456687462806`, regiao
`sa-east-1`. O estado fica no S3, com versionamento e bloqueio de escrita.

## Topologia e custo

- Uma VPC, duas zonas e dois nos privados `t3.medium`.
- Um EKS para `develop`, `homol` e `prod`, separados em namespaces.
- Um NAT compartilhado e um endpoint privado de Secrets Manager em uma zona.
- RDS privado em `fiap-database/infra/managed`; imagem em ECR em
  `fiap-application/infra/registry`.
- Um unico ALB privado atende os tres namespaces por caminhos separados.
  Tres APIs HTTPS do API Gateway chegam a ele por um VPC Link compartilhado.
  Nenhum Service Kubernetes fica exposto diretamente na internet.

EKS, EC2, NAT, endpoint, RDS, armazenamento e balanceador geram custos enquanto
provisionados. Compartilhar cluster/banco e usar um NAT reduz o custo fixo,
mas tambem compartilha capacidade e reduz a tolerancia a falhas de zona. Os
namespaces nao equivalem ao isolamento de contas ou clusters independentes.

## Aplicacao por CLI

```powershell
$env:AWS_PROFILE = '<perfil-com-permissao-de-infraestrutura>'
terraform init -backend-config=backend.hcl
terraform plan
terraform apply
```

`shared.auto.tfvars` contem somente identificadores e parametros sem segredos.
Credenciais permanecem nos perfis AWS locais, OIDC ou Secrets Manager.

## Deploy privado e observabilidade

### Mensageria da Fase 4 em `develop`

`phase4_messaging.tf` cria quatro tópicos SNS FIFO (`os`, `billing`, `inventory`,
`execution`), três filas SQS FIFO e uma DLQ por fila. As assinaturas usam filtros
no corpo JSON da mensagem; `raw_message_delivery=true` entrega o mesmo contrato
que os consumidores aceitam. A política de cada fila permite envio somente dos
tópicos previstos desta conta.

| Fila | Origem e tipos aceitos | Consumidor |
| --- | --- | --- |
| `execution_commands` | OS: `ExecucaoSolicitada`, `ExecucaoCancelamentoSolicitado` | `ms-execution` |
| `saga_results` | Billing: `OrcamentoCriado`, `OrcamentoAprovado`, `OrcamentoRecusado`, `PagamentoAprovado`; Inventory: `EstoqueReservado`, `EstoqueLiberado`; Execution: `ExecucaoEnfileirada`, `ExecucaoIniciada`, `ExecucaoConcluida`, `ExecucaoCancelada` | `ms-os` |
| `notifications` | OS: `service-order.status-changed` | `ms-notification` |

Os outputs `phase4_topic_arns`, `phase4_queue_urls` e `phase4_dlq_urls` fornecem
os identificadores para configurar cada serviço. As filas têm retenção de quatro
dias, visibilidade de 60 segundos e enviam mensagens para DLQ após cinco
recebimentos sem sucesso. A DLQ retém as mensagens por 14 dias.

Esta etapa provisiona somente a mensageria de `develop`. Antes de ativar
`OUTBOX_PUBLISHER_ENABLED`, `SAGA_CONSUMER_ENABLED`, `EXECUTION_CONSUMER_ENABLED`
e `NOTIFICATION_SQS_ENABLED`, é preciso criar as permissões IAM por serviço e
passar os ARNs/URLs pelo deploy. O executor de deploy atual atende apenas
`ms-os` e mantém o publicador desligado. Não aplique essas flags isoladamente:
o fluxo exige que produtores e consumidores estejam prontos e que as DLQs sejam
monitoradas. Homologação e produção serão recursos próprios em uma próxima etapa.

`fiap-platform-bootstrap` cria os namespaces e instala o chart New Relic
`8.0.34`, com metricas, eventos, logs e instrumentacao Java. O agente Java usa
um digest imutavel. Esse executor precisa de administracao do cluster para
instalar CRDs, webhooks e agentes.

`fiap-eks-deploy` recebe `IMAGE_URI` e `DEPLOY_NAMESPACE`, aplica Deployment,
Secret, Service e HPA, aguarda o rollout e verifica `/actuator/health`, incluindo
o banco, a injecao do agente e o recebimento real de transacoes no New Relic.
O probe privado `fiap-observability-probe` consulta apenas contagens agregadas;
o executor de deploy nao recebe a API key do New Relic.
Seu acesso Kubernetes esta restrito aos tres namespaces. O Deployment
usa `envFrom.secretRef`; senhas nao sao copiadas para seus campos de ambiente.

Os executores CodeBuild so cobram durante a execucao. Usam a API EKS privada,
sem abrir o endpoint do cluster para runners publicos do GitHub. O workflow
aguarda o resultado do CodeBuild e falha quando o deploy falha.

O repositorio `fiap-k8s` sincroniza os tres secrets `NEW_RELIC_*` existentes no
GitHub para `fiap/shared/newrelic`; nenhum valor precisa passar por maquinas
dos integrantes. A excecao `bootstrap_feature_ref` no bootstrap OIDC deve
permanecer `null` depois da verificacao inicial. E-mail usa `MAIL_TIPE=NONE`
enquanto a integracao real de notificacoes estiver pendente.

## Terraform no CI/CD

O job Deploy shared platform aplica esta raiz somente depois de um merge em prod.
O papel `fiap-gh-terraform-fiap-k8s` aceita apenas essa branch e gerencia os
recursos FIAP; ele nao administra usuarios IAM nem o provedor OIDC. A instalacao
de observabilidade acontece depois do apply e a promocao depende de ambos.
Veja [o fluxo completo](../../docs/CI-CD.md).

## Monitor HTTPS

`fiap-uptime-probe` roda a cada cinco minutos via EventBridge, fora da VPC,
e verifica health e JWKS das tres URLs publicas do API Gateway. Envia somente
status, ambiente e duracao ao New Relic como `FiapUptimeCheck`. A chave de ingestao
e carregada do Secrets Manager em memoria. Os dashboards incluem disponibilidade
HTTPS e tempo da verificacao; alertas detectam falhas e 15 minutos sem sinal.
O monitor nao substitui a regressao autenticada de negocio executada no deploy.
