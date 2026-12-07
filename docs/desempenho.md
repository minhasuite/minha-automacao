# Desempenho

Medido no servidor da casa em 10/11/2026 (2 h): web p50 200 ms, p95 1,1 s,
máximo 7,8 s. Os lentos eram o quadro das câmeras de nuvem sem vídeo
(`GET /cameras/:id/quadro`) e a recarga de widget (`GET /paineis/:id/w/:widget_id`),
que relia os ~507 pontos do local a cada quadro. O que mudou:

## Painel

- **Lista de pontos com cache curto** (`Dashboards::Cache.points`): o Resolver lê
  os pontos e aparelhos do local na primeira vez que um widget pede, a partir das
  linhas cruas guardadas na memória do processo. A chave é o carimbo do local
  (`Dashboards::Cache.stamp`, uma consulta de ~0,3 ms): contagem e soma do `xmin`
  (versão da linha no Postgres) de pontos, aparelhos e áreas, mais o último
  comando recente e o último alerta. Qualquer gravação, inclusive `update_column`,
  troca o carimbo: valor velho nunca volta. Cada pedido monta os próprios objetos
  (o Resolver mexe no valor do ponto em `Points::Inflight.as_expected`).
- **Recarga de widget** resolve só aquele widget (`Resolver#widget`) com a lista
  acima; os pontos do `points` do JSON são só os que ele usa.
- **Painel resolvido** (`Resolver.cached`, web Início/painel e
  `GET /api/v1/dashboards/:id`): guardado por painel + versão + papel + idioma +
  minuto (o `visible_if` por hora e o tema da noite mudam no minuto) + carimbo, por
  no máximo 60 s. Rascunho/prévia não usa. O que o widget lê de outras tabelas
  (histórico do gráfico, agenda, diário) fica no máximo 60 s atrasado. Nos testes o
  painel resolvido não fica guardado (`Dashboards::Cache.enabled = true` liga).


## Primeira abertura do painel (11/2026)

Na casa, o `Dashboards::Resolver` do painel "Casa" (11 visões, ~507 pontos) levava ~2,3 s
frio; o cache só ajudava quente. Três mudanças, sem mexer em facts/style/hero/autoplay:

- **Só a visão aberta** (`Resolver.new(..., only_view:)`, `Resolver.cached(..., view:, lazy: true)`):
  a web (Início e `/paineis/:id`) resolve só a visão que abre (`?view=`, a do aparelho,
  `open_if`, `start_view`, a primeira: a mesma escolha do `Dashboards.pick_view`); as outras
  vêm com `lazy: true`, sem widgets (título, ícone, caminho, tema e topo continuam). As abas
  da web já são links, então cada visão se resolve ao abrir. O app pede
  `GET /api/v1/dashboards/:id?lazy=1` e, ao trocar de aba, `?lazy=1&view=<id>`; sem `lazy`
  (app antigo) continua tudo.
- **Pré-aquecimento** (`Dashboards::Prewarm` + `DashboardPrewarmJob`): ponto que muda
  (`Point#report!`) ou painel publicado/padrão trocado chama `Prewarm.touch(site)`; no máximo um
  job por local a cada 5 s resolve a visão que abre do painel padrão de cada pessoa/papel
  (web e app, `Dashboard.default_for`) e guarda no `Rails.cache` (Solid Cache, comum aos
  processos). `Dashboards::Cache.resolved` lê a memória do processo, depois o cache comum,
  e só então resolve. A chave continua com o carimbo do local (qualquer gravação de ponto
  troca): o pré-aquecido vale até a próxima leitura de aparelho; numa casa com medição
  chegando a cada segundo, ele acerta menos, e quem salva é o caminho frio curto.
- **Menos consultas e menos voltas no Resolver**: `Points::Query` calcula "o que existe" uma
  vez por resolução e começa pelos pontos da área quando a consulta tem `area` (cartão de
  área, modelo de card); irmãos do tile (brilho, cor, recursos, robô) por
  `Resolver#device_points`; áreas por `Resolver#area` (sem `find_by` por cartão); última
  execução das automações numa consulta (`Resolver#automation_runs`, antes uma por tile);
  risco da cena pelos pontos já lidos (`Scene.max_risk`); modelo de card uma vez por chave
  (`Resolver#memo`).

Medido no banco de dev (`bin/rails perf:seed_paineis` = "Casa Perf": 10 cômodos, 500 pontos,
20 automações como tiles, 6 cenas, cartão de área e modelo por cômodo, 12 visões;
`bin/rails perf:painel`, frio = sem cache, mediana de 5):

| | antes | depois |
|---|---|---|
| painel inteiro (12 visões) | 311,8 ms, 64 consultas | 81,4 ms, 9 consultas |
| só a visão que abre (Início, a mais pesada) | — (resolvia todas) | 52,4 ms, 9 consultas |
| outra visão sob demanda (troca de aba) | — | 10,6 ms, 5 consultas |
| visão que abre, pré-aquecida (outro processo) | — | 3,7 ms |
| um widget (tempo real) | 24,4 ms, 5 consultas | 8,8 ms, 3 consultas |

O servidor da casa é mais lento que a máquina de dev (a proporção de ~2,3 s para os 312 ms
daqui é de ~7x); pela mesma proporção, a primeira abertura do Início deve ficar perto de
0,4 s e a troca de aba perto de 0,1 s. Conferir no Saúde → Desempenho depois do deploy.

## Tempo real

- **Avisos agrupados** (`Points::Broadcast`): medição (`measure`, `counter`) avisa
  no máximo uma vez a cada 1,5 s por ponto; a primeira mudança sai na hora e as
  seguintes viram um aviso no fim da janela (a tela relê o ponto e pega o último
  valor). Liga/desliga, porta, movimento, mudança de qualidade e o fim de comando
  saem sempre na hora. `address.notify_s` no ponto troca a janela (0 = na hora). A
  janela é por processo (quem lê os aparelhos é o worker).
- **Navegador** (`application.js`): junta avisos em 250 ms mas nunca segura mais
  que 1 s, recarrega cada quadro uma vez e, com a aba escondida, guarda para quando
  ela voltar.
- **Por que não mandar o valor pronto**: o texto e o estado do widget dependem do
  papel de quem vê (cadeado, comandos) e de contas sobre vários pontos (cartão da
  área, contadores); mandar HTML/valor por papel no stream do local multiplicaria
  as escritas no Solid Cable. Ficou o aviso só com o id + recarga do quadro,
  agrupada nas duas pontas.

## Histórico

- **Banda morta padrão** (`config/deadbands.yml`, `Points::Deadband`): medição sem
  `deadband` próprio só grava leitura nova quando muda mais que o valor da unidade
  (W 1, V 0,5, A 0,01, °C 0,1, % 1…; `device_class` sobrepõe). `deadband` do ponto
  manda (0 = grava toda mudança); acumulador (`total`, `total_increasing`) não tem
  banda. O valor do ponto e as telas não mudam.

## Câmeras

- `Drivers::Go2rtc.frame` (web `/cameras/:id/quadro` e API `/points/:id/snapshot`):
  câmera de nuvem (`on_demand`) ou que vem falhando busca o quadro em segundo plano
  (até 2 threads no processo web) e responde na hora com o último quadro guardado
  (até 1 h; `X-Camera-Offline: 1` se ela está fora) ou 503 "offline". As boas da
  rede de casa continuam na hora. `X-Frame-At` = hora do quadro.
- A espera depois de uma falha (`FAIL_HOLD`, 60 s) dobra a cada falha seguida até
  15 min (`MAX_HOLD`); quadro bom zera.
- `?w=` (web pela largura do quadro na tela, app pela largura da tela): o servidor
  redimensiona com o libvips para a menor de 320/480/640/960/1280 que cobre e guarda
  ao lado do original.

## Fila

- `ExecuteCommandJob` na fila `commands` (prioridade -10). Tarefas lentas
  (`SlowJob`: rollup, manutenção do histórico, backup, varredura de integração,
  firmware, gravações, migração do HA, atualização) na `slow`, prioridade 10, e no
  máximo `JOB_SLOW_THREADS` (2) rodando juntas pelo semáforo do Solid Queue
  (`limits_concurrency`, grupo "lentas"). Continua **um processo** de worker com
  `queues: "*"`: dois `workers` no `config/queue.yml` abririam outro processo e os
  ouvintes (Tuya, MQTT…) subiriam duas vezes.

## Saúde → Desempenho

`Perf` soma na memória de cada processo (contagem, soma, pior) o tempo de cada tela
(`process_action.action_controller`) e de cada tipo de widget (`Resolver`) e, no
máximo uma vez por minuto, junta no balde da hora no `Rails.cache` (24 baldes). A
verificação `Health::Checks::Performance` mostra as 5 telas e os 5 widgets mais
lentos (média e pior); média acima de 1 s (tela) ou 300 ms (widget) = atenção, sem
aviso.

## Saúde → Serviços (issues#154)

`Health::Checks::Services` mostra o retrato atual da memória e da CPU de cada serviço, lido do
supervisor (`GET /system/services`, `docs/aplicativos.md`) por `Host.services` (cache de 30 s no
`Rails.cache`, chave `host:services`, `timeout` de 10 s; erro não fica guardado). Primeiro item:
**Memória da máquina** ("X de Y MB em uso · Z MB livres", do `/proc/meminfo` do supervisor). Depois
um item por serviço rodando, do que mais usa memória para o que menos ("412 MB · 3,2 % CPU"; CPU %
de um núcleo, como o `docker stats`), e os parados no fim em ordem alfabética ("Parado", sem
números). Chave do item `service:<nome>` (o Ignorar sobrevive). Atenção (nunca erro, nunca aviso nem
push: `alerts: false`) quando a memória livre fica abaixo de `FREE_MIN_PCT` (15%) do total ou um
serviço passa de `SERVICE_MAX_PCT` (50%). Só aparece o container que existe: serviço que o perfil
leve não criou não entra. Sem supervisor (VPS, dev) ou com ele fora do ar, um item ok "Não disponível
neste servidor". Sai igual em `GET /api/v1/health` (chave `services`) e no app pela `/screen` da
Saúde. A leitura só acontece quando a tela ou a API pedem (o `HealthCheckJob` não roda verificação
sem aviso) nem o resumo do integrador (`Integrator::Report` pula `services`). Histórico do consumo fica
para outro card.

## Perfis: threads, conexões e Postgres (`MA_PERFIL`)

O instalador escolhe o perfil (`docs/instalacao.md`, "Perfil"): `padrao` para 4 núcleos e
6 GB com aplicativos ao lado; `leve` para máquina com até 4,5 GB **ou que esquenta**. O
padrão não grava nada no `.env` (vale o `${CHAVE:-padrão}` do `docker-compose.local.yml`);
o leve grava as chaves da coluna "leve". Valores em `install.sh` (`perfil_valor`).

| Serviço | Variável | Padrão | Leve | Por quê (leve) |
|---|---|---|---|---|
| web | `WEB_CONCURRENCY` | 2 | 1 | cada Puma é um processo Ruby com o app inteiro carregado; um a menos é o maior corte de memória do perfil (tabela abaixo). Uma tela lenta segura as outras: conferir o p95 em Saúde → Desempenho |
| web | `RAILS_MAX_THREADS` | 3 | 3 | igual: com um processo só, menos threads seguraria o tempo real e o quadro de câmera; mais disputaria o GVL |
| web | `DB_POOL` (`DB_POOL_WEB`) | 10 | 8 | 3 do Puma + 4 do Action Cable + Solid Cable; o quadro em segundo plano espera a vez em vez de abrir mais |
| worker | `JOB_CONCURRENCY` | 1 | 1 | os ouvintes exigem um processo só |
| worker | `JOB_THREADS` | 6 | 3 | comandos + tarefas curtas; casa pequena tem pouco comando ao mesmo tempo, e os comandos têm prioridade na fila (`commands`, -10) |
| worker | `JOB_SLOW_THREADS` | 2 | 1 | uma tarefa lenta por vez (rollup, backup, varredura): o pico de CPU que esquenta a máquina |
| worker | `DB_POOL` | 24 | 18 | nunca abaixo de threads + Solid Queue + ouvintes: 3 threads + 2 do Solid Queue (busca da fila e batimento) + 12 ouvintes e leitura periódica + 1 de folga (no padrão, 6 + 2 + 12 + 4). Abaixo disso o worker trava esperando conexão |
| db | `shared_buffers` (`PG_SHARED_BUFFERS`) | 256 MB | 128 MB | o banco de uma casa pequena cabe; o resto fica no cache do sistema |
| db | `max_connections` (`PG_MAX_CONNECTIONS`) | 100 | 40 | o leve abre no máximo 1 × 8 + 18 = 26 (mais o backup e o `psql` de manutenção); cada vaga reserva memória compartilhada |
| db | `work_mem` (`PG_WORK_MEM`) | 4 MB | 2 MB | teto por ordenação/agrupamento; as consultas do painel e do rollup cabem, e o pico de memória cai |
| worker | `CAMERA_PRELOAD` | off | off | a pré-carga (um RTSP aberto por câmera o tempo todo, `docs/cameras.md`) já vem desligada; o leve grava `off` para deixar explícito |

Total de conexões: padrão 2 × 10 + 24 ≈ 44; leve 1 × 8 + 18 = 26. As conexões só abrem
quando usadas. Ficam ligados nos dois perfis: ouvintes Tuya, MQTT, ONVIF e DVR, a leitura
periódica (sem eles a casa para de responder) e a gravação contínua.

**O próximo a desligar em máquina pequena é a gravação contínua.** Ela só roda em câmera
com "Gravação contínua" (modo `continuous`, `Recordings::Recorder`), e cada uma segura um RTSP aberto no
go2rtc e grava no disco o tempo todo: o custo vai para o go2rtc (CPU e memória por stream)
e para o disco, não para o web. O leve não a desliga (decisão de 06/12/2026: é função que a
pessoa ligou); para cortar, troque a câmera para "Grava quando há movimento" ou ponha
`RECORDINGS=off` no `.env`.

### Memória e CPU por serviço (medido)

Medido em 06/12/2026 na máquina de desenvolvimento (`hd-fedora`, 32 núcleos, podman) com
`script/perf/perfis.sh <perfil> ghcr.io/minhasuite/minha-automacao:44b6cd4 3`: stack local
(`docker-compose.local.yml`: db, web, worker, mosquitto, go2rtc, supervisor) com o `.env`
gravado pelo próprio `install.sh`, instalação **vazia** (sem aparelho, câmera nem ouvinte
ativo), tela de entrada aberta 20 vezes, 3 min parado e média de 6 amostras de `stats` a
cada 20 s. Rode de novo com a imagem e a casa do cliente para ter o número de lá.

| Serviço | Padrão: MiB | Padrão: CPU % | Leve: MiB | Leve: CPU % |
|---|---|---|---|---|
| web | 355 | 1,2 | 251 | 1,1 |
| worker | 436 | 1,9 | 439 | 1,9 |
| db | 101 | 0,7 | 88 | 0,7 |
| go2rtc | 15 | 0,0 | 3 | 0,0 |
| supervisor | 27 | 0,1 | 25 | 0,1 |
| mosquitto | 1 | 0,0 | 1 | 0,0 |
| **total** | **936** | **3,9** | **806** | **3,8** |

Leitura: parado, o ganho está no web (um Puma a menos, ~100 MiB) e no Postgres
(`shared_buffers` menor; cresce com o uso, até 256 MB no padrão e 128 MB no leve). O worker
fica igual porque thread parada quase não custa: o ganho dele (metade das threads, uma tarefa
lenta por vez) aparece na **carga**, nos picos de CPU de rollup, backup e varredura, que é o
que esquenta a máquina. CPU % é de um núcleo; numa máquina de 4 núcleos o mesmo trabalho pesa
proporcionalmente mais. Com câmeras, o go2rtc passa a ser o maior consumidor depois do worker
(um stream por câmera em gravação contínua ou ao vivo).

## Números (dev, painel de teste com 500 pontos e 254 widgets)

`script/perf/seed.rb` cria o local "Casa grande" (10 áreas, 100 tomadas virtuais, 500
pontos) e `script/perf/bench.rb` mede (15 pedidos, p50). Máquina de dev (bem mais rápida
que o servidor da casa): olhe a proporção.

| Pedido | Antes | Depois |
|---|---|---|
| Painel inteiro, nada mudou | 120 ms (53 SQL) | 38 ms (38 SQL) |
| Painel inteiro, um ponto mudou | 122 ms | 120 ms |
| Recarga do cartão da área | 18,7 ms (7 SQL) | 10,6 ms (6 SQL) |
| Recarga do cartão da área, um ponto mudou | 20,8 ms | 17,6 ms |
| Recarga de tile | 17,1 ms | 10,5 ms |
| Recarga de contador (selo) | 18,3 ms | 11,1 ms |
| Recarga de lista por consulta | 25,0 ms | 16,6 ms |
| Resolver só do cartão da área | 7,1 ms | 3,4 ms |

Câmera fora do ar (go2rtc num IP que não responde, `script/perf/cam.rb`), cada vez que a
espera da falha vence: antes 3,0 s presos na thread do Puma a cada rodada (e até 15 s
com resposta lenta); depois só a primeira (3,0 s), as seguintes 8–10 ms.

## Calor do servidor da casa (18/11/2026)

O HP da casa desliga perto de 114 °C; trabalho de fundo que não serve a ninguém vira calor. Medido na casa e cortado:

- **Pré-aquecimento do painel**: rodava 139 vezes por hora (debounce de 5 s e qualquer ponto, inclusive o processador
  do servidor e a potência, que mudam a cada poucos segundos e deixam o painel pré-aquecido velho na hora). Agora
  `Dashboards::Prewarm::DEBOUNCE` = 30 s e medição (`Prewarm::NOISY`) só pré-aquece quando a qualidade muda
  (`Prewarm.worth?`).
- **Sensores com consulta (origem "*")**: `HelperTypes::STAR_DEBOUNCE` 5 → 15 s (132 recálculos por hora, 14 sensores
  importados do HA em cada).
- **Solid Cache**: em produção `max_size` 32 MB e `max_age` 1 dia (`config/cache.yml`). A entrada vencida só sai
  quando o cache bate no teto: com 256 MB eram ~20 mil painéis resolvidos velhos (~19 kB cada), 80% do banco.
