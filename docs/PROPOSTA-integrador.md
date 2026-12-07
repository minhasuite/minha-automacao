# Proposta: o MA nos clientes do integrador (várias instalações)

Aprovada em 24/11/2026 (etapas 1 a 3 e o freio feitos no mesmo dia; ver "Andamento" no fim). Cenário: o Herlon instala e mantém o Minha Automação na casa ou empresa
dos clientes dele. A plataforma continua livre (Apache 2.0): nada aqui é cobrança, licença ou nuvem paga. O
objetivo é cuidar de N instalações sem ir lá e sem entrar por SSH em cada uma.

## Onde estamos (24/11/2026)

| Peça | Estado |
|---|---|
| Saúde da instalação | Existe: `Health::CHECKS` (integrações, aparelhos, confiabilidade, filas, backup, disco, desempenho…) em Configurações → Saúde, com aviso diário ao dono |
| Métricas do servidor | Existem como pontos da integração Sistema (`SystemPlugin::METRICS`: disco, CPU, memória, atualização disponível…). **Falta** temperatura e "ficou sem rede" |
| Backup fora do local | Existe (`docs/backup.md`): cifra e manda de hora em hora (Google Drive, SSH, S3) e **restaura num banco temporário todo domingo**. Na casa do Herlon: Drive, 14 cópias, restauração ok em 22/11 |
| Atualização | Existe (`docs/instalacao.md`, `PROPOSTA-distribuicao.md`): canais Beta/Estável, atualizar sozinho na janela, volta sozinho se falhar. A casa ainda recebe por `bin/deploy-local` (fora do caminho do cliente) |
| Ver todas as instalações | **Não existe.** Hoje é SSH + consulta em cada servidor |
| Acesso remoto | Túnel montado à mão (casa do Herlon); o registro `RemoteAccess::PROVIDERS` existe |

## 1. Sinal de vida: cada instalação conta como está

A cada 5 minutos (e na hora, quando algo muda de estado) a instalação manda um resumo para a central do
integrador (`POST` https, um token por instalação):

- **Identidade**: id da instalação, nome do cliente, versão e canal.
- **Servidor**: tempo ligado, **temperatura da CPU** (nova, de `/sys/class/hwmon`), carga, memória, disco,
  worker vivo (batimento do Solid Queue), fila atrasada.
- **Rede**: se a internet e a rede de casa respondem; ao voltar de uma queda, **quanto tempo ficou fora**
  (o envio que não saiu fica guardado e vai quando a rede volta).
- **Casa**: as verificações de Saúde que já existem (só o status e quantos problemas por verificação), contagem de
  aparelhos e de pontos sem sinal, comandos que falharam e automações com erro nas últimas 24 h, chamadas de IA com
  erro, e quantos alertas de segurança o vigia de acesso incomum deu nas últimas 24 h (`house.security_24h`, issues#147;
  resumo antigo sem o campo vale 0). **Só contagens**: nome de aparelho fica de fora (na casa piloto, "Echo Suíte Eva" carrega o nome de uma pessoa).
- **Backup**: último dump local, última cópia fora, último teste de restauração e o resultado.
- **Segredos** (issues#161): a situação do cofre da instalação (`Secrets.inventory`, issues#146, sem
  recalcular idade nem prazo) em `"secrets"`: `{"total", "expired", "expiring" (a janela do cofre, 30 dias),
  "oldest_days", "pending": [{"kind", "state" (expired|expiring), "days"}]}`. `total` não conta os "não usados"; o
  mesmo segredo do `.env` em duas empresas conta uma vez. `kind` é a chave fixa do tipo que o cofre define
  (`Secrets::Entry#kind`: `device:<driver>`, `integration:<driver>`, `ai:<provedor>`, `http`, `webhook`,
  `server:<VARIÁVEL>`), nunca o rótulo livre. `pending` vai com os vencidos primeiro e no máximo 50 itens (o corpo
  tem teto de 64 KB). Sem segredo nenhum: zeros e lista vazia. **Nunca vai**: valor, final do valor, prefixo,
  digest, nome do aparelho, da pessoa, da casa, e-mail ou conta.

Versões do resumo (`schema`): 1 = o original; 2 = + `update` (issues#144). Chave nova dentro do schema 2 (como
`secrets`, issues#161) não muda o número: a central lê pela presença, e bloco ausente (schema 1 ou instalação ainda
sem a versão) = "sem dado", nunca problema.

**Fica de fora, de propósito (LGPD e confiança do cliente)**: imagem de câmera, nome de pessoa, localização,
conteúdo de aviso, histórico de leituras. A central vê **se** a casa está bem, não **o que** acontece nela.

Do lado do MA: uma classe `Integrator::Report` monta o resumo a partir do `Health` e do `SystemPlugin` (nada
calculado duas vezes) e um job recorrente manda (`IntegratorReportJob`). Liga pelo **código de registro** da central
(issues#142: primeira configuração, Configurações → Sistema ou `MA_CODIGO` no `install.sh`) ou, como alternativa
manual, com `INTEGRATOR_URL` e `INTEGRATOR_TOKEN` no `.env` (sem nenhum dos dois, desligado).

## 2. A central do integrador

**A própria Minha Automação, numa instância só dela na VPS, no papel de central** (mesma imagem, banco e
subdomínio próprios). Não é a instância de demonstração da VPS: aquela existe para o revisor da Play, com login de
teste, e não pode ver cliente. Reaproveita login, papéis, avisos com push para o celular do Herlon, a tela no padrão
Lista Clara e o app. Nada de produto novo. A tela só aparece onde `INTEGRATOR_HUB=1`.

- **Painel de frota** (issues#141): no topo, quantas instalações em cada situação (clicar filtra a lista por
  `?status=`) e quantas em cada versão.
- **Lista de clientes** com semáforo (ok / atenção / com erro), visto por último, versão e onda, backup fora de
  casa (data da última cópia, "não configurado", "com falha", restauração que falhou), segredos ("2 vencidos · 1 a
  vencer", "Em dia" ou "—" sem dado), temperatura, disco e o problema principal. Ordenada por quem precisa de atenção.
- **Página do cliente**: o último resumo, a seção **Segredos** (cada pendência com o tipo, vencido/a vencer e a
  idade em dias; "Todos os segredos em dia"; ou a nota para atualizar a instalação quando o resumo não traz o bloco),
  gráfico de temperatura/disco/memória (os resumos viram leituras, então o gráfico e o histórico que já existem
  servem), e o atalho para o acesso remoto dele. Tipo que a central não conhece aparece pela própria chave.
- **Avisos para o integrador** (não para o cliente), com o "voltou" quando resolve. Com a instalação ligada à
  central, os avisos técnicos do servidor do cliente (Saúde, menos as verificações da casa; temperatura e quedas
  do `ServerVitals`; resultado da atualização sozinha) vão **só para o integrador** (ajuste por instalação na
  página dela, ligado por padrão; a resposta do resumo leva `technical_alerts`). Se a central ficar mais de 1 hora
  sem responder, voltam ao dono. Bateria baixa, alertas e avisos das automações continuam com o dono, e a tela
  Saúde do cliente mostra tudo do mesmo jeito. Os avisos:
  - sem sinal há 15 min;
  - temperatura acima de 90 °C;
  - disco acima de 85%;
  - sem backup fora de casa configurado ou cópia falhando (com erro); cópia fora de casa atrasada (mais de 36 h,
    só a cópia fora de casa conta, o dump local não esconde) ou teste de restauração falhou;
  - worker parado ou fila atrasada;
  - versão atrás da **liberada para a onda dela** há mais de 7 dias (sem freio nenhum, a régua é a maior versão
    que a frota usa; a central não consulta as releases);
  - cliente fora do canal Estável ou piloto fora do Beta (issues#144; atenção, depois de 15 min, para a troca de
    grupo não avisar e "voltar" no resumo seguinte);
  - alertas de segurança nas últimas 24 h (issues#147, regra `security`, atenção: "N alertas de segurança nas
    últimas 24 h"; o detalhe fica no Diário da instalação, fonte "Segurança", que a central não vê);
  - segredo vencido no cofre do cliente (issues#161, regra `secrets_expired`, atenção: "2 segredos vencidos (IA ·
    anthropic, Servidor · DB_PASSWORD)"; um aviso enquanto durar e o "voltou" quando zera). "A vencer" só aparece
    na tela, sem push. A verificação "Segredos" da Saúde fica fora da regra `health` (`Watch::HEALTH_SKIP`), para o
    mesmo vencido não avisar duas vezes; resumo sem o bloco não avisa nada;
  - ficou sem rede (com a duração).
- O acesso de cada instalação nasce na central: "Nova instalação" mostra um código de registro (uso único, 7 dias)
  que a instalação troca por um token novo (`POST /api/v1/integrador/registro`); as linhas do `.env` ficam como
  alternativa. "Gerar novo código" na página da instalação serve para servidor reinstalado.
- **Aparelhos homologados** (issues#130): `/integrador/aparelhos` mostra, por driver/integração e modelo, o que
  foi testado na casa piloto, o que só passou em simulador e o que nunca foi testado, para não vender o que não
  funciona. Fonte em `config/homologacao.yml`; status e passo a passo em [aparelhos-homologados.md](aparelhos-homologados.md).

Alternativa mais simples, se preferir começar menor: um monitor "push" no Uptime Kuma por cliente. Só diz se
está vivo (nada de temperatura, backup ou problemas), por isso fica como plano B.

## 3. Atualização em ondas

- **A casa do Herlon no canal Beta**, atualizando sozinha pelo caminho normal ("Atualizar" lendo as releases),
  e não mais por `bin/deploy-local`. É o piloto do que o cliente vai receber.
- **Clientes no canal Estável**, atualizando sozinhos na janela da madrugada. A estável só sai quando a beta
  passou **N dias sem falha nos pilotos** (issues#144, 06/12/2026, no lugar das 48 h na casa do Herlon; N padrão
  3, editável em `/integrador`): ao menos um piloto a roda há N dias, com sinal, e nenhuma falha dela em piloto
  algum. Conta como falha: a atualização para a beta que voltou ou falhou (bloco `update` do resumo, schema 2) e os
  avisos `queue` e `health` abertos depois do início da beta naquele piloto (um aviso já aberto antes não conta);
  sem sinal (queda de luz na casa piloto), calor, disco, internet e backup não contam. O início e as falhas ficam
  em `installations.beta_runs` (poda de 90 dias); a regra é o `Integrator::Promotion`, e o `promover-estavel.yml`
  só promove a beta que `GET /api/v1/integrador/promocao` (token `INTEGRATOR_PROMOTION_TOKEN`) diz estar apta.
- **Grupo Piloto ou Cliente = a onda** (issues#141 e #144): cada instalação é de uma onda (escolhida na página
  dela) e o integrador libera uma versão por onda em `/integrador`, primeiro para o Piloto e depois para os
  Clientes (liberar para os Clientes uma versão que nenhuma casa do Piloto usa pede confirmação). A versão por onda
  é da empresa (`tenants.settings`). A onda também impõe o canal: a resposta do resumo leva `channel` (Piloto =
  `beta`, Cliente = `stable`), que vale acima do canal escolhido no servidor (só o canal; "atualizar sozinho"
  continua do servidor), e a central avisa quando um cliente sai do Estável ou um piloto sai do Beta (aviso
  `channel`, atenção). O bloco "Canais" no topo de `/integrador` mostra a beta em teste, os dias de cada piloto,
  as falhas, quando fica apta e quantos clientes rodam a estável.
- **Freio**: o sinal de vida recebe da central a versão mais nova liberada (`max_version`): a menor entre a da onda
  e o freio da própria instalação. Se uma estável der problema, o Herlon segura na central e nenhum cliente
  atualiza para ela até liberar. Quem já atualizou aparece na lista e na contagem por versão.
- A central mostra quem está em qual versão e quem atualizou ou voltou sozinho (o aviso que já existe no fim de
  toda atualização passa a ir também no resumo).

## 4. Backup de todos os clientes

- Destino padrão do integrador: **SSH na VPS, uma pasta por cliente**, cifrado com a senha de backup de cada
  instalação (`BACKUP_PASSPHRASE`, guardada no vault do `minha-infra`; nunca no repo). O Google Drive do cliente
  continua possível onde ele preferir.
- O teste de restauração semanal que já existe passa a contar no resumo: a central avisa se falhar.
- **Restaurar noutro hardware**: runbook curto e testado (servidor novo → `install.sh` → restaurar a cópia mais
  nova → aparelhos de volta). Teste de aceite: restaurar a casa do Herlon num segundo equipamento.

## Acesso do integrador na instalação do cliente (issues#133, 06/12/2026)

- **O Dono é o cliente.** Em instalação nova, a conta do integrador entra como `member` **sem papel fixo** em local
  nenhum. Administrador e dono da instalação são donos de todos os locais (`Site#role_for`), e com isso o acesso
  técnico não mudaria nada.
- O integrador só entra por **acesso técnico temporário**: o cliente abre Configurações → Pessoas → a conta do
  integrador → "Acesso técnico" e libera por 1, 4, 24 ou 72 h ou até uma data (em até 30 dias), nos locais
  escolhidos. Dá para encerrar na hora ("Encerrar acesso agora"). O app do cliente faz o mesmo pela mesma tela.
- O cliente vê o aviso no topo enquanto houver liberação, recebe aviso 15 min antes do fim e no fim, e o Diário do
  local mostra quem liberou, até quando, a entrada do integrador e o que ele cadastrou no período.
- É orientação de operação, sem código que force. Rebaixar a conta do integrador nas instalações que já existem é
  manual, cliente por cliente (no atalho "Trocar para membro" da página da pessoa), porque muda o acesso de quem já
  está em produção. Pedido de acesso iniciado pelo técnico e liberação pela central (`/integrador`) ficaram para
  depois.

## Acesso remoto de cada cliente pela central (issues#143, 06/12/2026)

- Na página da instalação, "Criar acesso remoto" cria o túnel Cloudflare (conta da MinhaSuite), a entrada e o DNS
  `ma-<nome>.minhasuite.com`; a página mostra endereço, situação, "Trocar token" e "Remover acesso", e a lista um selo.
- A resposta do resumo leva `"tunnel"` (`{url, token}` ou `null`); a instalação liga pelo supervisor com o provedor
  `central` e conta a situação no bloco `remote` do resumo. Túnel manual e token colado pelo dono valem antes.
- `CF_*` só no ambiente da central (`docker-compose.central.yml`, vazias por padrão); o `install.sh` aceita
  `MA_INTEGRATOR_URL`/`MA_INTEGRATOR_TOKEN`. Detalhe, prioridade e permissões do token em `docs/remote-access.md`.
- Migrar a casa piloto do `ms-tunel-casa` (autossh) é operação à mão depois do deploy.

## Fora desta proposta (próximas)

- Acesso remoto: o autosserviço (o cliente escolher o subdomínio sem o integrador) e o relay próprio (opção (b) de
  `docs/remote-access.md`). O acesso por cliente pela central saiu na issues#143 (seção acima) e o de técnico do
  integrador na issues#133 (seção acima).
- Confirmação real em todos os drivers e recuperar horário perdido depois de queda (item 1).
- Descoberta automática na instalação e receitas prontas (item 5).

## Etapas

1. **Temperatura e "ficou sem rede"** como métricas do Sistema e verificações de Saúde (vale já para a casa).
2. **Sinal de vida** (`Integrator::Report` + job) com fila local quando a rede cai.
3. **Central** na instância da VPS: lista, página do cliente, avisos.
4. **Freio de versão** e a casa do Herlon no caminho normal de atualização (canal Beta).
5. **Backup do integrador** (SSH na VPS) e o teste de restauração noutro equipamento.

## Teste de aceite

- Desligar a rede do servidor da casa por 20 min: a central avisa "sem sinal" em até 15 min e, quando volta,
  "voltou depois de 20 min"; o resumo guardado chega.
- Forçar temperatura (limite baixo de teste) e disco: a central avisa e depois mostra o "voltou".
- Segurar uma versão na central: um servidor de teste no canal Estável não atualiza para ela.
- Restaurar a cópia mais nova da casa num segundo equipamento e abrir o painel com os aparelhos.

## Andamento

- 24/11/2026: etapa 1 no ar na casa (`ServerVitals`, `ServerWatchJob`, verificação "Servidor" da Saúde). Etapas 2 e
  3 e o freio no código (`Integrator`, `Integrator::Report`, `Integrator::Watch`, `Installation`, `/integrador`,
  `POST /api/v1/integrador/resumo`, `Updates::Auto.held?`).
- 24/11/2026, noite: central no ar em `https://central-automacao.minhasuite.com` (`docker-compose.central.yml`, um
  container, ~530 MB; job `deploy-central` do CI; infra em `minha-infra/platform/minha-automacao-central`). A casa
  do Herlon é a primeira instalação ("Casa Herlon") e já manda o resumo.
- 06/12/2026 (issues#141): painel de frota (contagem por situação e por versão, filtro), coluna e avisos do backup
  fora de casa (`offsite_configured` no resumo; `offsite_missing`, `offsite_error`, `backup_late` só pela cópia fora
  de casa), aviso de versão atrasada pela régua da onda, ondas Piloto/Todos e avisos técnicos só para o integrador
  com volta ao dono.
- 06/12/2026 (issues#142): registro por código, sem SSH nem `.env`: código curto de uso único (7 dias) na "Nova
  instalação" e em "Gerar novo código", troca por token em `POST /api/v1/integrador/registro` (limite por IP),
  `Integrator.register!` (URL/nome/token cifrado em `storage/integrator.json`, saída pelo `SafeHttp`) usado pelo passo
  "Central do integrador" da primeira configuração, por Configurações → Sistema (ligar/desligar, AuditEvent
  `integrator.link`/`integrator.unlink`) e pela rake `integrador:registrar` do `install.sh` (`MA_CODIGO`/`MA_CENTRAL`).
  Parte 2: imagem pronta que pede o código no primeiro boot.

