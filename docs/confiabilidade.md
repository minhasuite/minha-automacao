# Confiabilidade

O que o servidor faz sozinho quando a rede, um aparelho ou o próprio worker
falham. Código: `Transient`, `Reliability`, `Automations::Sweeper`,
`Alexa::Throttle`, `Health::Checks::Reliability`.

## Nova tentativa só quando nada saiu (`Transient`)

`Transient.retryable?(erro, strict:)` olha o erro e a cadeia de `cause` (os
clientes embrulham o erro de rede no deles):

| Tipo | Exemplos | Repete? |
|---|---|---|
| conexão que nem abriu (`:connect`) | `Net::OpenTimeout`, `ECONNREFUSED`, `EHOSTUNREACH`/`ENETUNREACH`, DNS (`SocketError`), TLS no `SSL_connect`, erro com `Transient::NotSent` (`Tuya::Connection::ConnectError`) | sim, inclusive ponto crítico |
| recusa sem efeito (`:busy`) | HTTP 429/502/503/504 em erro com `Transient::Busy` (`Alexa::Client::Busy`, `Tuya::Cloud::Busy`; FCM e Web Push) | sim, menos ponto crítico (`risk: critical`: portão, sirene, fechadura) |
| o resto | `Net::ReadTimeout` (o pedido pode ter chegado), conexão que caiu no meio, recusa do aparelho, erro desconhecido | **nunca** |

- **Comandos** (`ExecuteCommandJob`): falha repetível volta o comando a
  `pending` (erro "Tentativa N falhou: …", `commands.attempts`) e o job se
  reagenda em 5 s, 30 s, 2 min (ou o `Retry-After`), **nunca além do
  `Command::TTL`** (1 min desde a criação). Na prática são até 3 tentativas.
  Nova tentativa que chega tarde à fila vira `failed` ("prazo esgotado").
- **Push** (`SendPushJob`): cada transporte devolve os aparelhos em que nada
  chegou (`deliver_some`); só eles recebem nova tentativa (5 s, 30 s, 2 min).
- **Nuvem** (Tuya `Tuya::Cloud.http`, Xiaomi `Miio::Cloud#request`): conexão que
  não abriu tenta mais uma vez na hora (`Transient.with_retry`); o comando
  ainda tem a nova tentativa do job.

## Alexa: um anúncio por conta e ritmo

- Aviso ou ação "Falar" para vários `alexa:<ponto>` da mesma conta (integração +
  cliente da Amazon) = **um** `announce` com todas as Echo
  (`Points::Command.call_group`). A trilha continua com um comando por Echo:
  todos com o mesmo `batch_id` (= id do líder); o líder executa
  (`Drivers::Alexa#execute_group`) e os outros copiam o status dele.
- `Alexa::Throttle`: pedidos da mesma conta saem com 1,5 s entre eles; um 429
  segura a conta pelo `Retry-After` e o comando volta à fila (dentro do TTL).
  Recusa passageira não deixa a integração "Com erro".

## Aparelho sem sinal

`Reliability.signal_lost(device)`: status `offline`/`error` (leitura periódica,
ouvintes) **ou** os últimos 3 comandos falharam, e o último contato passou do
limite. Último contato (`Reliability.last_contact`) = o mais recente entre o
local (`last_seen_at`), o da nuvem (`cloud_seen_at`) e o último comando
confirmado: o aparelho com IP que saiu da rede local mas a nuvem ainda vê (o
portão) continua sendo comandado pela automação, mesmo com o status offline
(`docs/saude-aparelhos.md`, "Contato local × nuvem"). Limite por instalação:
`tenants.settings["reliability"]["dead_device_hours"]` (padrão 24).

- Comando de **automação** (`source: "automation"`: automações, cenas,
  agendas, avisos na Echo…) não chama o driver: vira `skipped` com
  "Aparelho sem sinal há X: comando não enviado." e passo pulado no trace (a
  execução segue).
- Comando de **pessoa** (web, app, voz, Alexa) sempre tenta: é por ele (ou pela
  leitura periódica) que o aparelho volta.

## Rotina diária e relatório das 08:00 (`SignalReport`, issues#115)

Aparelho sem sinal **não avisa na hora** nem se repete: o assunto é só de um
relatório por dia, às 08:00 de cada instalação (fuso do primeiro local,
`Notifications.zone`), para dono e administradores. `SignalReportJob` roda a
cada 10 min (`config/recurring.yml`, bloco "confiabilidade") e decide pela hora
local de cada instalação; o estado do dia fica em
`tenants.settings["signal_report"]` (`started_on`, `repaired_on`,
`reported_on`, `scanned`). Hora fixa, sem ajuste.

**Quem entra:** sem sinal agora (status `offline`/`error` ou os últimos
comandos falhando, a regra do `Reliability.signal_lost`, mas **sem** o limite
de `dead_device_hours`) e com o último contato há mais de 1 h. No aparelho com
IP o contato que conta é o local (o portão que só a nuvem vê entra, com os dois
contatos na tela); sem IP, o mais recente entre local, nuvem e comando
confirmado. Fora: virtual, desativado, removido. **Novo** = último contato nas
últimas 24 h; **antigo** = antes disso.

**Reparo (a partir das 07:30, uma vez por aparelho por dia):**

1. reconectar: a leitura do reparo "Reconectar" (`PollDeviceJob` com
   `reconnect: true`, só leitura; só driver com `Polling.supported?`);
2. IP novo: se a conta (`integration.found`) ou o anúncio UDP (abaixo)
   trazem outro IP, troca como o "Usar o IP novo"
   (`Diagnostics::Fixes::ApplyIp.apply!`, AuditEvent `device.ip_update` com
   `user_id` nulo, de/para e `source` = `udp` ou `account`) e reconecta de novo;
3. varrer a conta (`Integrations.start_sync!`), no máximo uma vez por
   integração por dia, só da integração com aparelho sem sinal.
4. sonda da sub-rede (issues#416, passo `probe`, no fim da rotina): os
   `tuya_local` com chave em que o IP novo deu `none` entram numa varredura só
   por instalação (`Tuya::Probe`, no máximo uma por dia: `probed_on` em
   `tenants.settings["signal_report"]`). Achou = troca o IP pelo mesmo
   `ApplyIp.apply!` (AuditEvent `device.ip_update` com `source` = `probe`, a
   versão que respondeu junto), grava `ok` com "de → para" e reconecta; não
   achou = `none`. No mesmo passo, os `tuya_cloud` com chave e anúncio fresco
   vão para a rede local (`Tuya::GoLocal`, com o ajuste `auto_local` ligado).

Nunca manda comando a aparelho. O que tentou fica em `DeviceRepair` (por
aparelho e dia local, `steps` na ordem, `recovered`), guardado 30 dias
(`SignalReport::KEEP`), na exportação e no "zerar dados". Se o servidor estava
fora às 07:30, o reparo roda quando ele volta, antes do relatório. Reparo que
começou e não terminou (reinício no meio) recomeça depois de 30 min.

**Relatório (08:00):** `Notifier.notify!` sem `user` (dono e administradores),
`dedup_key` `relatorio-sem-sinal:<tenant>:<data local>`, `tag`
`relatorio-sem-sinal`, `url` `/saude-aparelhos/relatorio`, prioridade alta
quando há crítico. Título: os críticos pelo nome ("Portão da frente e mais 3
aparelhos sem sinal") ou só a contagem; corpo: pendentes, novos e reparados
hoje. Sem pendência, nada sai (e nada sai à tarde quando outro aparelho cai:
amanhã ele entra). O resumo diário opcional (`Notifications::Digest`) não
mudou. **Crítico** = ponto `critical`, capacidade `gate`, `device_class`
gate/garage_door/lock/siren ou nome de portão, fechadura ou sirene (a regra
`Tuya::Import::RISKY` mais "fechadura"): vem num grupo próprio no topo da
página e no título.

**Página** `/saude-aparelhos/relatorio` (link na Saúde dos aparelhos; no app
pelo AppScreen, e o toque no push abre ela): locais em que a pessoa é técnico
ou dono, por local; grupos "Portão, fechadura e sirene", "Novos", "Antigos" e
"Reparados hoje" (voltou depois do reparo de hoje, não conta como pendente).
Cada aparelho: local/área, desde quando (local e nuvem separados quando tem os
dois), causa provável (`offline`, `hub_down`, `integration_down`,
`ip_changed`, a regra da Saúde dos aparelhos), o que a rotina tentou e o que
precisa da pessoa (texto fixo por causa e driver em
`signal_report.need.*`). Estados: tudo em dia, rotina que ainda não rodou
hoje. IP só para quem cadastra (`Sensitive`).

**Na sombra** (instalação inteira, `settings["shadow"]`), nem reparo nem aviso.

### Fim do aviso repetido

Os itens "<local>: aparelhos sem sinal" (verificação Aparelhos e pontos) e
"aparelhos sem sinal há mais de X h" (Confiabilidade) continuam na Saúde com o
mesmo status, mas com `quiet: true` no `Health::Item`: o `Health.alert!` não
avisa deles. O `Health.alert!` já era um por problema por dia; o ciclo de 10
min vinha da conferência da nuvem Tuya (`Tuya::CloudListener`,
`RECONCILE_EVERY` = 600 s): ela gravava os pontos do aparelho com IP sem sinal
na rede local como "bom", a leitura local os derrubava para "indisponível" de
novo, e cada volta era um evento de qualidade e uma mudança na contagem de
pontos indisponíveis (que regra ou automação da instalação pode estar olhando).
Agora o valor da nuvem entra, mas o ponto indisponível de aparelho com IP sem
sinal continua indisponível até a rede local responder
(`Drivers::TuyaLocal.report`). Regra ou automação criada pela pessoa não foi
alterada.

### Anúncio UDP dos aparelhos Tuya (`bin/tuya-udp-watch`)

O aparelho Tuya anuncia o próprio IP em broadcast a cada poucos segundos
(6666 = 3.1 em claro; 6667 = 3.3/3.4 cifrado com a chave UDP pública; 6699 =
3.5 em AES-GCM). O sidecar `tuya-udp-watch` (Ruby puro; decodificador em
`app/services/tuya_announce.rb`) só ouve e manda device_id, IP e versão para
`POST /api/v1/tuya/announces` quando vê IP novo para o device_id ou a cada 30
min por aparelho; pacote que não decodifica é ignorado. A API casa com
aparelho `tuya_local` ou `tuya_cloud` já cadastrado (`external_id`) nos locais
da chave e grava `devices.announced_host`/`announced_at`, sem trocar o
`address.host`; device_id desconhecido é ignorado. O `tuya_cloud` com local_key
vai para a fila da rede local (`Tuya::GoLocal`, no máximo uma vez por hora por
aparelho, a versão anunciada primeiro; ver `docs/integracoes.md`, "Tuya da
nuvem para a rede local"). A troca é do reparo da rotina e do "Usar o IP novo"
(anúncio das últimas 24 h vence a conta). Sem o sidecar, a rotina segue sem
esse passo.

Para ligar no servidor da casa:

1. Configurações → Chaves: crie uma chave de integração só com **write**, nos
   locais com aparelho Tuya local;
2. no `.env` do servidor: `TUYA_UDP_WATCH_KEY=<a chave>`;
3. `docker compose -f docker-compose.local.yml --profile tuya-udp up -d tuya-udp-watch`
   (rede do host; as portas 6666/6667/6699 não podem estar presas por outro
   ouvinte, como o LocalTuya do HA na mesma máquina).

## Execuções sem dono (`Automations::Sweeper`)

`AutomationSweepJob` no início do worker (2 min depois, fecha o que rodava
antes do início) e a cada 5 min (`config/recurring.yml`, bloco
"confiabilidade"):

- `running` sem atualizar há `run_max_minutes` (padrão 15) → `interrupted`
  (passo no trace); a próxima da fila (`queued`) começa; ramo de "Em paralelo"
  avisa o pai (que falha).
- `waiting` com `resume_at` vencido há mais de 2 min: retoma
  (`AutomationResumeJob`) se o atraso é menor que `run_max_minutes`; se é
  maior, fecha como `interrupted` em vez de agir fora de hora.

## Avisos de falha repetida (Saúde)

Verificação **Confiabilidade** (Configurações → Saúde): aparelhos sem sinal
(só informa), ponto com 3 comandos seguidos falhando, automação com 3
execuções seguidas falhando/interrompidas e pico de comandos com falha (≥ 10
na última hora). Itens com erro viram aviso (app + push) pelo `HealthCheckJob`,
um por problema por dia (`dedup_key`). `failure_streak` muda o 3. Aparelho
sem sinal não avisa daqui (`quiet`): só pelo relatório das 08:00 (acima).

A fila parada (tarefa pronta esperando > 5 min, trabalhador sem sinal) não
pode ser avisada pelo próprio worker: o `Reliability::Watchdog` roda numa
thread do supervisor do Solid Queue (`SolidQueue.on_start`,
`RELIABILITY_WATCHDOG=off` desliga), olha a verificação "Fila de tarefas" a
cada minuto e manda o aviso com o push na hora.

## Estado real dos sensores

Sensor de porta, movimento e afins só fala quando muda: evento perdido deixa o
ponto preso num valor que já passou (10/11/2026: o "fechou" do portão nunca
chegou e o escalonamento avisou por horas).

- **Conferência da nuvem Tuya**: com o MQTT da conta conectado, o
  `Tuya::CloudListener` relê o estado de todos os aparelhos a cada
  `RECONCILE_EVERY` (10 min, 2 pedidos). Corrige o evento que se perdeu entre a
  nuvem e o servidor; erro na conferência não derruba o tempo real.
- **Redefinir estado** (página do ponto, técnico+; `POST /api/v1/points/:id/reset`):
  ponto que não recebe comando (contato, movimento, violação, problema, enum,
  medição) ganha o valor informado pelo `report!` (automações e alertas veem a
  mudança) e um `AuditEvent` `reset` na linha do tempo. Até o aparelho empurrar
  um evento, a releitura do estado completo (conferência, conexão curta) não
  desfaz a correção (`address.reset_at`, `Points::Reset.held?`).
- **Desatualizado**: com "Desatualizado se aberto há mais de (min)" no
  formulário do ponto (`address.stale_open_s`), o `Points::Stale.tick`
  (RunSchedulesJob) põe a qualidade `stale` no sensor aberto além do limite e
  manda **um** aviso (`dedup_key` por abertura). Releitura com o mesmo valor
  mantém o "desatualizado"; valor novo ou "Redefinir estado" volta a "Bom".
  Escalonamento que não deve insistir num estado em que ninguém confia usa a
  condição "Ponto está" com a situação "Bom".

## Zigbee: confirmado só com resposta do aparelho (15/11/2026)

Publicar no zigbee2mqtt não garante que o comando chegou: com a rota caída, o z2m registra `Delivery failed` e o
comando ficava "confirmado" aqui (caso do interruptor do escritório). Agora o `Drivers::Mqtt` espera o estado novo
voltar (eco do z2m, gravado pelo `Mqtt::Listener`) por até `confirm_wait` s (10; 0 nos testes) nos pontos com tópico
de estado em `Z2M_BASE_TOPIC/…`; sem resposta, o comando falha com `NoReply` ("não respondeu pelo Zigbee"), que não é
repetido sozinho (pode ter chegado). Botão (`payload_press`), `command_map` e MQTT genérico não esperam.

### Nova tentativa do Zigbee sem resposta (18/11/2026)

Às 23:30 de 17/11 a rede do servidor estava fora (voltou às 23:32) e os "desligar" da iluminação externa falharam
sem nova tentativa. Agora `Drivers::Mqtt::NoReply` repete só o que não faz mal chegar duas vezes
(`Command::IDEMPOTENT`: ligar, desligar, definir; nunca "alternar") e nunca em ponto crítico: comando de automação
em 5 s, 30 s, 2 min e 5 min (`ExecuteCommandJob::NO_REPLY_WAITS`), com prazo `Command::AUTOMATION_TTL` (10 min,
`Command#deadline`); comando de pessoa, uma vez em 5 s dentro do `Command::TTL`.

## Sinais vitais do servidor (`ServerVitals`, 24/11/2026)

`ServerWatchJob` a cada minuto grava o batimento, confere a internet (`Internet.probe`) e lê a temperatura da CPU
(`/sys/class/hwmon`: coretemp, k10temp, acpitz…; no Raspberry Pi, a zona térmica). Viram aviso ao dono e aos
administradores: **ficou sem internet** (ao voltar, com início, fim e duração; queda menor que 2 min não avisa),
**ficou desligado** (batimento parado mais de 5 min, no primeiro minuto depois de ligar) e **servidor quente**
(2 minutos seguidos em 95 °C ou mais; no máximo um por hora). Aparecem também na Saúde (verificação "Servidor") e
na integração Sistema (pontos "Temperatura do servidor", "Servidor sem internet" e "Última queda do servidor").
Estado em `storage/server-vitals.json`. É a etapa 1 da `docs/PROPOSTA-integrador.md`.

## Tuya: a nuvem de reserva do comando local (issues#416)

O `tuya_local` ligado à conta (ponto com `address.code` e aparelho com
integração) manda pela nuvem (`Drivers::TuyaCloud`) quando não tem IP **ou**
quando a conexão local nem abriu (`Transient::NotSent`, o
`Tuya::Connection::ConnectError`, também na conexão do ouvinte). Depois que algo
saiu pela rede (set enviado e a leitura estourou, ou erro do `write_dps` que não
é `NotSent`), o erro sobe como sempre: a nuvem nunca repete um comando que pode
ter chegado. Ponto crítico segue a mesma regra. Sem `address.code` ou sem
integração, sobe o erro local.

