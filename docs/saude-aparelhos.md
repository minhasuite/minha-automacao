# Saúde dos aparelhos

Tela `/saude-aparelhos?site_id=…` (Configurações → Saúde dos aparelhos, botão
na lista de dispositivos, link na Saúde do sistema). Mostra, por local, o que
está com problema nos aparelhos, o **motivo provável** e **reparos seguros**.
Abre igual no app pelo `AppScreen` (`GET /api/v1/screen?path=/saude-aparelhos`):
os reparos viram formulários e links, sem tela própria no app.

Quem vê e repara: técnico ou dono do local (é diagnóstico de cadastro). Cada
reparo ainda pede o papel dele (`Fix#role`). IP, URL e MAC no texto ficam
ocultos para quem não cadastra (`Sensitive.scrub`).

**Nada aqui comanda aparelho.** Reparar é ler de novo (reconectar), varrer a
conta, mudar cadastro (IP, área, nome do canal), apagar cadastro órfão ou levar a outra tela
(substituir, editar, reconfigurar, parear).

## Peças

| Peça | Onde |
|---|---|
| Registro de regras | `Diagnostics::RULES` (`app/services/diagnostics.rb`), classes em `app/services/diagnostics/rules.rb` |
| Registro de reparos | `Diagnostics::FIXES`, classes em `app/services/diagnostics/fixes.rb` |
| O que as regras olham | `Diagnostics::Context` (aparelhos, pontos, hub de cada filho, inventário da conta, duplicados, pulos de leitura, quedas e reinícios: cada um numa consulta só) |
| Quedas e reinícios | `Diagnostics::Drops` (`drops`/`reboots`): a contagem das regras `unstable` e `rebooted` e da parte "Aparelhos instáveis" do resumo diário |
| Limiares | `config/device_diagnostics.yml`; o local muda por cima em `sites.settings["device_health"]["values"]` (formulário "Ajustes deste local") |
| Silenciar | `sites.settings["device_health"]["snoozed"]` = `{ref → até}`; AuditEvent `device_health.snooze` |
| Saúde do sistema | verificação `device_health` em `Health::CHECKS` (`Health::Checks::DeviceHealth`, uma linha por local com a contagem; só informa, `alerts: false`) |
| Aviso por regra | `Diagnostics.notify!` no `HealthCheckJob` (a cada 10 min; uma notificação por achado por semana, `dedup_key`) para as regras com `notify: true`; cada uma liga pelo seu ajuste do local (`describe notify_setting:`): `battery_notify` na bateria, `unstable_notify` em `unstable` e `rebooted` |
| Tela | `Web::DeviceHealthController`, `web/device_health/show` + `_finding` |

Achado (`Diagnostics::Finding`): regra, sujeito (aparelho, ponto ou
integração), aparelho, severidade (`info`/`warn`/`error`), motivo, detalhe,
reparos, desde quando, silenciado até. `ref` = `"<regra>:<id do sujeito>"`.
Informação (`info`, ex.: sem área) aparece na tela mas não conta na Saúde.

## Regras que vêm com o produto

| Chave | Sujeito | Quando | Reparos |
|---|---|---|---|
| `integration_down` | integração | status `error` e ≥ `integration_min_devices` aparelhos dela sem sinal (coordenador Zigbee, conta vencida); os filhos não repetem | reconfigurar, varrer |
| `hub_down` | aparelho | sem sinal e com ≥ `hub_min_children` filhos (`address.via` = `external_id` do hub) sem sinal; os filhos não repetem | reconectar, varrer, substituir |
| `offline` | aparelho | `status` offline/erro há ≥ `offline_hours` de contato **local**; erro depois de `offline_error_days` ("queimado"). Com IP: motivo fala de DHCP; com IP e a nuvem vendo dentro de `offline_hours`: "a nuvem ainda vê, a rede local não" (vence o "queimado"; a gravidade segue o local). Detalhe com os dois contatos | usar IP novo, reconectar, varrer, parear, editar, substituir, apagar |
| `ip_changed` | aparelho | o inventário da conta (`integration.found`) traz outro `address.host` para o mesmo `external_id` | usar IP novo, reconectar, varrer |
| `removed` | aparelho | `removed_at` (sumiu da conta da nuvem) | substituir, varrer, apagar |
| `no_points` | aparelho | nenhum ponto, cadastrado há ≥ `no_points_grace_hours` | varrer, editar, apagar |
| `duplicate` | aparelho | mesmo driver + `external_id`, ou mesmo driver + campos de `duplicate_address_keys` (host, porta, canal, caminho…: câmeras do mesmo DVR não contam); o achado fica no mais novo | substituir, apagar |
| `camera_no_stream` | aparelho | driver `go2rtc` sem ponto `stream` ou com stream sem fonte (`Drivers::Go2rtc.source` nil: sem IP, caminho ou senha) | editar, reconfigurar, substituir |
| `no_area` | aparelho | sem área e nenhum ponto com área (`info`) | definir área |
| `channel_no_name` | ponto | canal de comando (onoff/dimmer/color/setpoint, não helper, ativo) em aparelho com 2+ pontos da mesma capacidade, com nome de fábrica (`Point#default_channel_name?`; `info`) | dar nome |
| `battery_low` | ponto | `device_class: battery` (ou `devices.battery_point_id`) ≤ `battery_low_pct`; erro ≤ `battery_critical_pct`; avisa (`notify: true`) | — |
| `zero_reading` | ponto | medida ≤ 0 há ≥ `zero_hours` da classe (umidade do solo 0% = fora da terra) | reconectar |
| `value_stuck` | ponto | medida igual há ≥ `stuck_hours` da classe com o aparelho online | reconectar |
| `value_jump` | ponto | duas leituras seguidas (`readings`, últimas `jump_lookback_hours`) com diferença ≥ `jump` em ≤ `jump_minutes` | reconectar |
| `rebooted` ("Reiniciou") | aparelho | ponto de tempo ligado (`uptime_points`) voltou a zero ≥ `unstable_drops` vezes em `unstable_days` dias; erro no dobro. Motivo: watchdog, superaquecimento ou falta de energia; avisa (`unstable_notify`) | reconectar, editar |
| `unstable` ("Cai e volta") | aparelho | caiu e voltou ≥ `unstable_drops` vezes em `unstable_days` dias; erro no dobro. Não vale sem sinal agora (fica `offline`), coberto por hub/integração fora, removido nem com `rebooted` (um achado por aparelho). Motivo: energia, rede ou superaquecimento; avisa (`unstable_notify`) | reconectar, editar |

## Cai e volta e Reiniciou (issues#123)

O DVR que reinicia pelo watchdog, o roteador e o servidor caem e voltam sem
ficar "sem sinal" na hora em que alguém olha. As duas regras contam o que
aconteceu na janela (`Diagnostics::Drops`, uma consulta por local cada):

- **Queda** = evento `kind: "quality"` de um ponto do aparelho com `payload.to`
  `unavailable` ou `error`, seguido da volta a `good` (consulta em `events` com
  `point_id IN (...)`, índice `(point_id, at)`). `stale` (sensor aberto além do
  limite, `Points::Stale`) não é queda. Pontos do mesmo aparelho no mesmo minuto
  = uma queda; queda que voltou em menos de `unstable_min_down_s` não conta; o
  minuto em que `unstable_mass_devices` ou mais aparelhos do local caíram juntos
  não conta para nenhum (foi servidor, rede ou integração: o roteador já aparece
  em "Reiniciou").
- **Reinício** = ponto de tempo ligado achado por dado (`uptime_points` no YAML:
  `address.field` igual ou terminando em `_<field>`; hoje `uptime` em h ou s do
  Fritz, UniFi, Synology, UPnP e SMLIGHT) cujo valor cai entre duas leituras
  seguidas (`readings` com `LAG`). No `host_up_since` do Sistema (texto ISO, com
  `since: true`), reinício = valor novo mais de `jitter_s` (300 s) depois do
  anterior: `SystemPlugin.booted_at` arredonda ao minuto e oscila 1 min sem reiniciar.
  Integração nova com tempo ligado = o campo dela na lista, sem código.
- **DVR**: o ouvinte (`DvrEvents::Listener.run_once`) marca a volta: ao reabrir o
  fluxo, os pontos de movimento `unavailable` voltam a `good` com o mesmo valor
  (`DvrEvents.restore`). Só a qualidade muda, então gatilho e espelhamento não
  disparam (`Point#report!` só chama `Automations.on_change` com valor novo).
- Detalhe: "N quedas em D dias · última há X" / "Reiniciou N vezes em D dias · última há X".
- **Motivo pelo log do DVR** (issues#148, `DvrLogs`, docs/cameras.md "Log do DVR"): com a conta do log no
  aparelho do DVR, o achado ganha "último reinício no log do DVR: <motivo> em <data>" e o aviso espera a leitura
  da janela (no máximo 24 h) por até 15 s para trazer "· última: <motivo> às HH:MM"; sem conta, com falha ou
  demora, o aviso sai igual. A volta do DVR também põe a leitura na fila (limite de 5 min, pausa de 1 h depois
  de um 401).
- O resumo diário (`Notifications::Digest::Unstable`, docs/push.md) usa a mesma
  contagem nas últimas 24 h, com 1 ou mais ocorrências: "DVR caiu 3 vezes,
  Roteador reiniciou 1 vez", até 4 nomes e "e mais N".

Ajustes (`config/device_diagnostics.yml`):

| Chave | Padrão | Na tela | O que é |
|---|---|---|---|
| `unstable_drops` | 3 | sim (2–50) | quedas ou reinícios na janela para virar achado; o dobro = erro |
| `unstable_days` | 7 | sim (1–30) | janela, em dias |
| `unstable_notify` | true | sim | avisar (uma vez por aparelho por semana) |
| `unstable_min_down_s` | 60 | não | queda mais curta que isso não conta |
| `unstable_mass_devices` | 5 | não | minuto com tantos aparelhos caídos juntos não conta |
| `uptime_points` | `uptime` (h, s), `host_up_since` | não | pontos de tempo ligado da regra "Reiniciou" |

## Contato local × nuvem

O aparelho guarda dois contatos (issues#114, 05/12/2026):

- `devices.last_seen_at` e `status`: no aparelho **com IP** (`address.host`),
  só a resposta local os renova (leitura periódica `TuyaLocal.poll`/`reconnect`,
  ouvinte `Tuya::Listener`, a conexão curta do comando). O status cai para
  offline pela leitura que falha (`Polling` → `unavailable!`) ou pelo ouvinte.
- `devices.cloud_seen_at`: todo contato da nuvem (releitura do `CloudListener`,
  MQTT, varredura da conta: `Drivers::TuyaCloud.report`/`seen!`). Os pontos
  continuam recebendo o valor da nuvem.

Aparelho **sem IP** (`tuya_cloud`, Zigbee atrás do hub, fechadura, câmera,
`tuya_local` sem IP): a nuvem é o único contato e renova também `last_seen_at`
e `status`, como antes. O "sem sinal desde" (`Diagnostics::Context#offline_since`,
`Health::Checks::Devices`) é sempre o `last_seen_at`; com IP, é o local. O selo
"novo" sai com qualquer contato. A automação segue o mais recente dos dois
(`docs/confiabilidade.md`). A página do aparelho e o `DeviceSerializer`
(`cloud_seen_at`) mostram os dois.

Reparo só aparece quando serve (`Fix.available?`): "Usar o IP novo" só com IP
diferente na conta ou anunciado na rede (UDP, `bin/tuya-udp-watch`;
`docs/confiabilidade.md`), "Reconectar" só em driver com leitura (`Polling`),
"Varrer" só com integração, "Substituir" só com outro aparelho no local etc.

## Reparos

| Chave | Tipo | O que faz |
|---|---|---|
| `apply_ip` | ação | grava no `address.host` o IP que o aparelho Tuya anunciou na rede nas últimas 24 h (UDP, `announced_host`) ou, sem anúncio, o do inventário da conta; AuditEvent `device.ip_update` (de/para e `source` `udp`/`account`). A rotina diária (`SignalReport`) usa o mesmo `ApplyIp.apply!`, sem pessoa |
| `reconnect` | ação (comando sensível) | `PollDeviceJob(reconnect: true)`: leitura, Tuya tenta as versões do protocolo |
| `scan` | ação | `Integrations.start_sync!` (traz IP, chave, pontos e marca removidos) |
| `reconfigure` | link | assistente da integração (`connect_integration_path`) |
| `pair` | link | tela de pareamento Zigbee (ver abaixo) |
| `replace` | link | "Substituir aparelho" (`Devices::Replace`) |
| `set_area` | formulário | escolhe a área (auditado pelo `Device`) |
| `name_point` | formulário | "O que este botão acende?" com a sugestão; grava `points.name` (AuditEvent `update` com a pessoa; a `key` não muda) |
| `edit` | link | edição do aparelho (IP, RTSP, versão) |
| `delete_device` | ação com confirmação (perigo) | AuditEvent `device.orphan_delete` com nome, driver, `external_id`, integração, área e chaves dos pontos; depois apaga |

Na tela, o reparo é refeito na hora: o controller roda o diagnóstico de novo e
só executa se o achado ainda existe e ainda oferece aquele reparo.

## Relatório de aparelhos sem sinal

`/saude-aparelhos/relatorio` (botão "Relatório de sem sinal" no topo desta
tela; o push das 08:00 abre ela, no app pelo AppScreen): o que a rotina
diária (`SignalReport`, a partir das 07:30) tentou em cada aparelho sem sinal e
o que ainda precisa da pessoa, por local, com portão, fechadura e sirene no
topo. Mesma regra de acesso desta tela (técnico ou dono do local). Detalhes em
`docs/confiabilidade.md` ("Rotina diária e relatório das 08:00").

## Canal sem nome (issues#121)

Canal de interruptor multicanal que entra como "Interruptor 1..4" chega assim ao
painel, à voz, à Alexa (`alexa_label`) e à ponte Matter (`BridgeExposure#label`).
A regra `channel_no_name` acusa o canal e o reparo `name_point` pergunta o que ele
acende.

- **Nome de fábrica**: `Point.default_channel_name?(nome, capacidade)`, com a lista num
  lugar só, `Point::DEFAULT_CHANNEL_NAMES` (`app/models/point.rb`): "Liga/desliga" e
  equivalentes, "Interruptor/Switch/USB/Luz/Light/Ponto/Canal/Relé N" (com o
  "(brilho)" do dimmer da Tuya), mais o rótulo da capacidade em pt/en/es
  (`labels.capabilities`). Acrescentar um nome de fábrica = um padrão nessa lista.
  Não é o `generic_name?` (regra de exibição), que pega "Sala 3", o próprio nome
  sugerido: o achado nunca sumiria.
- **Canal** = ponto de comando de uma capacidade que aparece 2+ vezes no aparelho
  (`Points::ChannelName.channels`): a lâmpada com "Liga/desliga" e "Intensidade" não
  é multicanal.
- **Sugestão** (`Points::ChannelName.suggest`, o mesmo serviço da adoção): 1) o nome
  do de-para do HA (`ExternalRef` com o ponto de alvo e nome que não seja de fábrica);
  2) área do ponto ou do aparelho + nº do canal ("Sala 3"; o nº vem do nome de
  fábrica, senão do dp, senão da posição); 3) vazio.
- **Salvar** (`Points::ChannelName.rename!`): recusa vazio, mais de 60 caracteres
  (no reparo e na adoção, não no modelo: nomes antigos longos continuam valendo) e
  nome de fábrica, com a mensagem no campo e o valor digitado
  (`Diagnostics::FieldError` → a tela volta com 422). `alexa_name` e
  `BridgeExposure.name` iguais ao nome antigo são limpos (passam a seguir o nome);
  o que a pessoa escreveu diferente fica.
- **Alexa**: o MA não manda `AddOrUpdateReport`; a Alexa só vê o nome novo na
  próxima descoberta. Ponto com `alexa_exposed` recebe no salvo "Peça à Alexa para
  descobrir aparelhos". O `endpointId` (id do ponto) não muda: as rotinas seguem.
- Nunca comanda o aparelho para descobrir o que ele acende.

## Sem área e limiar por classe (paineis-ia)

- "Sem área" não vale para aparelho de serviço ou de conta: o plugin da integração diz
  `roomless?` (`Integrations::Plugin`, padrão false; true em clima, agenda, sistema, speedtest,
  speedtest tracker, app do celular, Alexa e Google Home). Plugin novo de serviço = `def self.roomless? = true`.
- Limiar por classe do sensor com dica (`class_hints:` no `config/device_diagnostics.yml`): sensor de
  solo que se declara `humidity` (AY-303Z e afins, ou nome com solo/soil/planta/vaso) usa `moisture`,
  que é ruidosa e não tem "pulo absurdo" (só fora da terra e valor parado). `Diagnostics::Context#sensor_class`.

## Estender

- **Regra nova**: classe `< Diagnostics::Rule` com
  `describe key:, label:, description:, subject: :device|:point|:integration, severity:, icon:` [`notify: true, notify_setting: "<ajuste booleano>"`],
  `texts` com en/es (o `i18n_coverage_spec` confere), `applies?(sujeito, ctx)`
  e, se precisar, `finding` (chame `super(..., severity:, reason:, detail:, since:)`)
  e `fixes` (chaves de `FIXES`). Nome em `Diagnostics::RULES`. Limiar novo vai
  no YAML; se o local puder mudar, em `settings` + `editable` (o formulário sai do YAML)
  e o texto do campo em `device_health.settings.<chave>` nos três `web.*.yml`.
- **Reparo novo**: classe `< Diagnostics::Fix` com `describe key:, label:, icon:, kind:, role:, confirm:, danger:`,
  `available?(finding, ctx)` e `call(finding, user:, params:)` (ação/formulário)
  ou `url(finding)` (link). Nome em `Diagnostics::FIXES`. Nunca comande aparelho.
  Formulário declara o campo em `field(finding, ctx)` → `{type: :select|:text, name:,
  label:, value:, options:, maxlength:, help:, hide_label:}`; a partial desenha pelo
  que o reparo diz (sem `case` pela chave) e o controller só passa esse parâmetro.
  Erro de campo = `raise Diagnostics::FieldError.new(msg, field:, value:)`.
- **Classe de sensor nova** para leitura suspeita: linha em `sensors:` do YAML.

## Pareamento Zigbee (TODO de integração)

O fluxo de pareamento é do branch `zigbee-assistente`. O reparo `pair` lê a
rota nomeada em `pair_route` (`config/device_diagnostics.yml`, hoje vazio) e
chama `<pair_route>_path(site_id:, device_id:)`; só aparece para drivers de
`pair_drivers` (`mqtt`). Ao juntar os branches, ponha o nome da rota criada lá
(ex.: `pair_route: zigbee_pairing`) e confira que ela aceita esses parâmetros.

## Testes

`spec/services/diagnostics_spec.rb` (cada regra, limiares do local, silenciar,
reparos, Saúde, aviso de bateria e o aviso por regra, cai e volta e reiniciou), `spec/services/digest_unstable_spec.rb`
(parte "Aparelhos instáveis" do resumo), `spec/services/dvr_events_spec.rb` (volta do DVR) e `spec/requests/device_health_spec.rb`
(tela, filtros, reparar/silenciar/ajustes, papel por local e o AppScreen).
Canal sem nome: `spec/services/channel_name_spec.rb` e `spec/requests/channel_names_spec.rb`.
