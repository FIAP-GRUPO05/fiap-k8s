# CI/CD dos serviços da Fase 4

## Rota de promoção

Cada repositório de aplicação segue `feature/* → develop → release/vX.Y.Z → prod → main`.
O merge em `develop` publica uma imagem imutável para desenvolvimento; a mesma imagem,
identificada por digest, é promovida para homologação e produção após os respectivos
PRs. `main` espelha o código de produção. Não se reconstrói a imagem entre ambientes.

O workflow reutilizável `phase4-service-ci.yml` valida a rota do PR, compila com Java
21, executa testes, mede cobertura, procura vulnerabilidades e segredos, constrói a
imagem Docker e a examina. Cada serviço chama o workflow por SHA fixo e informa seu
próprio limite de cobertura. O primeiro consumidor é `ms-os` (90%).

## Isolamento entre aplicações

Cada serviço terá repositório ECR, imagem, ServiceAccount, Deployment e Service
Kubernetes próprios. `ms-os`, `ms-billing`, `ms-inventory` e `ms-notification` terão
banco, usuário e segredo PostgreSQL exclusivos por ambiente. `ms-execution` terá
tabela DynamoDB exclusiva por ambiente, atendendo ao requisito de banco NoSQL da
Fase 4. Os BFFs não terão acesso direto a bancos de microsserviços. Nenhum serviço
receberá credenciais de banco de outro serviço.

O publicador de `ms-os` envia `OsAberta` ao tópico SNS FIFO após a transação local ser
registrada na outbox. Os consumidores receberão mensagens por filas SQS próprias,
com DLQ e processamento idempotente. A topologia de filas e as permissões de cada
consumidor serão adicionadas junto com os contratos e handlers correspondentes.

## Etapas de ativação

1. Implantar o workflow reutilizável e ativar seu primeiro consumidor, `ms-os`.
2. Provisionar os bancos exclusivos sem remover os bancos da aplicação legada.
3. Provisionar ECR, permissões OIDC por repositório, deploy privado via CodeBuild,
   recursos Kubernetes e identidade de pod. Validar o deploy em `develop`.
4. Conectar SNS/SQS, DLQs, outbox e inbox aos serviços que implementam os contratos.
5. Ativar a esteira em `ms-billing`, `ms-execution`, `ms-inventory`,
   `ms-notification`, `bff-customer` e `bff-office` quando cada repositório tiver
   aplicação, testes, JaCoCo e Dockerfile.
6. Promover o mesmo digest para `homol` e `prod` com testes de regressão e checagem
   de saúde reais antes de propor o PR seguinte.

Antes da ativação em AWS, validar o perfil da conta `456687462806` e a confiança
OIDC do GitHub Actions. O erro atual de `AssumeRoleWithWebIdentity` interrompe os
checks de PR dos repositórios de infraestrutura antes de Terraform ou deploy.

### Piloto de deploy do `ms-os`

O bootstrap cria o repositório ECR `ms-os` com tags imutáveis e uma role OIDC que
aceita apenas pushes na branch `develop` desse repositório. A plataforma cria o
CodeBuild `fiap-phase4-service-deploy`, que acessa o cluster privado. O script de
deploy aceita apenas o digest SHA-256 da imagem ECR do serviço, obtém o segredo
`fiap/develop/postgres-ms-os` e cria ServiceAccount, Secret, Deployment e Service
no namespace `develop`. O readiness probe e o resultado do rollout bloqueiam a
publicação seguinte quando o pod não está saudável.

O job é ativado pela variável de repositório `FIAP_PHASE4_DEPLOY_ENABLED=true`.
Deixe-a desativada até aplicar o bootstrap, a plataforma e o banco da Fase 4.
O publicador de outbox segue desligado no piloto enquanto SNS/SQS ainda não foram
provisionados. As promoções para homologação e produção serão habilitadas após a
validação do piloto em desenvolvimento.
