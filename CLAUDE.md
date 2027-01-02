# minha-automacao — guia rápido

Monolito Rails 8.1: web (Hotwire) **e** API `/api/v1` do app Flutter
`minha-automacao-app`, no mesmo processo. É o servidor de automação da
MinhaSuite (casa, loja e fábrica), no lugar do Home Assistant. Roda inteiro
num servidor local (Linux com Docker, túnel Cloudflare para fora); não há
central/borda nem `EDGE=1`. Na VPS roda só a **instância de demonstração**
(`minhaautomacao.minhasuite.com`, religada em 16/11/2026 para a revisão da Play:
o app pede um servidor e o revisor do Google entra numa casa de aparelhos
virtuais; ver "Deploy"). Produto em
`../docs/PROPOSTA.md`; modelo de dados, DSL, API e decisões em
`../docs/ESQUEMA-V1.md`; stack em `docs/adr/0001-stack.md`. O padrão da suíte
está na skill `padrao-suite`; aqui só o que é deste repo.

**Estado:** base da suíte (empresa, usuários, auth da API, convites, push,
notificações, IA da instalação, telemetria, páginas legais e conta) +
**F1**: locais, áreas, papéis por local, dispositivos, pontos, etiquetas (só
modelo), na web (`/locais`) e na API + **F2**: comandos rastreados
(`Command`, `Points::Command` → `ExecuteCommandJob` → `Drivers.for`),
histórico (`readings` particionada, `reading_rollups`, `events`), tempo real
(Solid Cable, `PointsChannel`) e página do ponto com gráfico + **F3**: driver
`tuya_local` (3.1/3.3/3.4/3.5), ouvinte persistente, importação do LocalTuya
e o servidor local da casa (`docker-compose.local.yml`, `bin/deploy-local`) +
**F4**: primitivas declarativas (`pulse_ms`/`max_on_s`, `PointLink`,
`Schedule`, `Scene`, `NotifyRule`, `AlertRule`/`Alert`) na web (página do
ponto, `/locais/:id/automacao`, `/alertas`) e na API +
**F5**: dashboards dirigidos pelo servidor (`Dashboard`, versões, automático,
editor web, widgets ao vivo, API; formato em `docs/dashboards.md`) no Início +
**F6**: automações com a DSL JSON (`Automation`, versões, `AutomationRun` com
trace, simulação, editor de blocos em `/locais/:id/automacoes`, API e webhook;
referência em `docs/automacoes.md`) + **F8 (1ª metade)**: drivers `mqtt`
(Mosquitto, ouvinte, descoberta do zigbee2mqtt) e `go2rtc` (câmeras, widget
`camera` com quadro e ao vivo por WebRTC passando pelo Rails) + **F8 (2ª metade)**:
`integrations` (conta da Alexa), drivers `xiaomi_miot` (robô por miIO local,
widget `vacuum`) e `alexa` (anúncio/fala, canal `alexa:<ponto>` nos avisos). + **F8c**:
integrações de conta como plugins (`Integrations::Plugin`, catálogo, assistente,
varredura e adoção; Tuya/Smart Life por QR, Xiaomi, Alexa, DVR Hikvision,
MQTT/Zigbee2MQTT, importar do HA) e a lista de dispositivos do local
(`docs/integracoes.md`) + **F8d**: Configurações, pessoas, chaves e visões
dos painéis + **F8e**: helpers como plugins (`HelperTypes`, aba "Helpers"
do local; `docs/helpers.md`) + **F8f**: gatilhos, condições e ações da DSL
como plugins, seção "Automações e cenas" (Automações · Cenas · Scripts ·
Blueprints · Regras simples), scripts com campos, cenas com captura e
blueprints com importação do HA (`docs/scripts.md`, `docs/blueprints.md`) +
**F8g**: aplicativos (Configurações → Aplicativos, loja, catálogo em
`config/apps/*.yml` e o supervisor com o socket do Docker; `docs/aplicativos.md`) +
**F9**: widget `energy` "Consumo e custo", Alexa Smart Home (OAuth + diretivas
v3 + "Expor para a Alexa"; `docs/alexa-skill.md`), Google Agenda / ICS como
plugin de integração e a ação "Chamar HTTP" com `SafeHttp`
(`docs/api-integracoes.md`). Nada disso é módulo da casa: widget, plugin de
integração, plugin de gatilho/condição/ação e registro de interfaces. +
**Lote 1 (paridade HA)**: PWA + Web Push (VAPID), canais do aviso como
plugins (`Notifier::Channels`) e transportes de push (`Push::TRANSPORTS`),
aviso com botões, imagem e link, gatilho/espera "resposta de aviso",
`continue_on_error` e `response_variable` (`docs/push.md`) + **Lote 2**: IA da
instalação (provedores como plugins em `Ai::PROVIDERS`, chave do usuário
cifrada, Configurações → IA com teste, padrão, limite mensal e uso; ações
"Pedir à IA" e "Gerar dados por IA"; "Perguntar à casa" no card `ask`, no "Falar com a casa" e na caixa "Perguntar sobre
este período" do Diário (web e app, com a janela e os filtros da tela como padrão, issues#153), sem tela própria, vê o estado
atual e o histórico (Diário até 30 dias, conexão, energia até 12 meses) por ferramentas só de leitura em até 3 voltas,
com as fontes do papel de quem pergunta e nunca as Entradas, origem `historico` no uso; `docs/ia.md`) e
conjuntos de dados (aba Dados, ações "Registrar/Consultar dados", helper
Consulta; consultas em `Datasets::AGGREGATES`; `docs/dados.md`) + **Lote 3**:
câmera RTSP/ONVIF como plugin (`CameraPlugin`, `Onvif`, movimento por
PullPoint no `Onvif::Listener`), câmera Tuya por dados no mapa (movimento
decodificado por `Points::Decode`, sensor de pulso `hold_s`, sirene crítica),
sessão própria da Alexa (`Alexa::Auth`: login da Amazon no navegador, 2FA lá,
renovação pelo refresh token; rotina como comando `routine`) e a ação
"Falar" pelos canais de fala do `Notifier` (`docs/cameras.md`) + **Lote 4**:
clima por plugin (`Weather::PROVIDERS`, integração Clima, ação "Ler previsão
do tempo", widget `weather`), widgets como plugins (`Dashboards::Widgets`;
Texto com Liquid e Markdown mínimo), `visible_if` com faixa, OU e tela,
consultas sobre o conjunto de pontos (`Points::Query`: painel, Liquid
`points_where`, `count_points(...)` e afins), eventos (gatilho "Evento",
"Disparar/Esperar evento", `automation_finished`), integração Sistema (disco,
backup, automações e integrações como pontos) e importação de automações e
scripts do HA como blueprints + **Lote 5**: importador do HA completo
(aparelho, início do sistema, horário vindo de ponto, cena, script, helpers,
id do gatilho) com o Jinja comum traduzido para expressão e Liquid
(`Blueprints::Jinja`, entrada `[[chave]]` no texto), gatilho "Sistema
iniciou", sensor calculado com `previous`, "a cada", data e hora e atributos
(`points.attrs`), "para cada" no Repetir e voz (STT/TTS) como capacidade dos
provedores de IA, com as ações "Transcrever áudio" e "Gerar fala". +
**Lote 6**: Tuya na nuvem como no HA (Zigbee atrás do hub, comando por
código do dp, MQTT em tempo real, eventos de botão; `docs/integracoes.md`). +
**F10**: modo sombra (automação, script, cena, local e instalação), linha do
tempo "teria feito", de-para de migração (`ExternalRef`), comparador com
fonte de referência como plugin (Home Assistant) e importação do HA em
sombra (`docs/migracao.md`). + **Lote 7**: Jinja dos blocos `{% %}`,
namespace, `last_changed`, `state_attr`, `is defined` e conjuntos de
entidades (`count_points`), ações "Anotar" e "Recarregar integração",
`rest_command` → "Chamar HTTP", valor do comando por Liquid, etiquetas e
sensores template da tela do HA na importação, item com perda refeito no lugar. +
**Lote 8**: cor de lâmpada pelo mapa de dados (`Points::Color`), gatilho por
atributo, ações "Comandar pontos por consulta" e "Resumo do histórico de
pontos", eventos do robô deduzidos da leitura, som/música/volume na Echo e o
importador do HA usando tudo isso. + **Lote 9**: última fala às Echo como
atributo (`Alexa::LastCalled`, só lê com alguém escutando), `trigger.attrs`,
câmera de nuvem com vídeo sob demanda (`Plugin.stream_url`, Tuya) e
"Limpar cômodos" por texto. + **F7**: API do app Flutter
(`minha-automacao-app`): tempo real pelo `/cable` com o access token,
`Site#points_stream`, `?view=app` nos pontos, quadro da câmera, resposta de
aviso pela API, FCM só de dados no Android e a integração "App do celular"
(`MobileAppPlugin`: bateria, carregando, Wi-Fi e presença como pontos;
`docs/app.md`). + **Paridade HA (vendas)**: Diário e Histórico da
instalação, painel de Energia por plugins (tarifa branca, fluxo, ranking,
comparação, painel pronto), Mapa e o assistente "Migre do HA em 10 minutos". +
**Produto (vendas)**: primeira configuração (`Onboarding::STEPS`), telas em
pt-BR/en/es (`config/locales/web.*.yml`, `Localized`), instalador `install.sh` (com o perfil `MA_PERFIL=leve|padrao` para máquina pequena ou quente),
atualização com um clique (`Updates`, `bin/ma-update`, supervisor
`/system/update`; `docs/instalacao.md`), acesso remoto por provedores
(`RemoteAccess`; `docs/remote-access.md`). **Produto aberto** (04/11/2026,
Apache 2.0): sem planos, licença, assinatura nem IA paga da suíte; tudo
liberado, a IA só com a chave da instalação. + **Fila e jobs**:
Configurações → Fila (`QueueMonitor`: Solid Queue, latência dos comandos fila
x aparelho por driver, tentar de novo/descartar; só o dono) e
`GET /api/v1/system/queue` (`docs/fila.md`). + **Tapo**: câmera TP-Link
Tapo como plugin (`TapoPlugin`: ONVIF na 2020 com a conta da câmera,
recursos por modelo em `config/device_maps/tapo.yml`, falar pela fonte
`tapo://` do go2rtc ao lado do RTSP, privacidade/LED/detecção/sirene pela API
local `Tapo::Client` atrás do `FeatureFlag` `tapo_control`;
`docs/cameras.md`). + **Confiabilidade**: nova tentativa só quando nada saiu
(`Transient`), anúncio único por conta da Alexa com ritmo (`Alexa::Throttle`),
execuções sem dono fechadas (`Automations::Sweeper`, status `interrupted`),
automação não comanda aparelho sem sinal (`Reliability`, comando `skipped`),
avisos de falha repetida pela Saúde e pelo vigia da fila, e aparelho sem sinal
só pelo relatório das 08:00 (`SignalReport`: reparo às 07:30 no fuso da
instalação, IP pelo anúncio UDP do `bin/tuya-udp-watch`, página
`/saude-aparelhos/relatorio`; a Saúde mostra mas não avisa)
(`docs/confiabilidade.md`).

## Rodar

```bash
docker compose -f .devcontainer/docker-compose.yml up -d     # pg 127.0.0.1:6299, app :4121
docker compose -f .devcontainer/docker-compose.yml exec -T app bash -c \
  'cd /app && bundle exec rspec && bundle exec rubocop --parallel && bundle exec brakeman -q'
```

`bash -c`, não `bash -lc`. Detalhes em `docs/DEV_ENV.md`. Seeds:
`bin/rails db:seed` (matriz de IA, flags e, só em dev, `teste@teste.com` /
`12345678`). Casa de demonstração (a mesma da VPS e dos vídeos da skill
`gravar-video`): `bin/rails runner db/seeds/demo.rb teste@teste.com` (4 áreas,
10 aparelhos virtuais e a zona Trabalho no tenant de um dono que já existe;
o `seeds.rb` não a carrega). Web: `bin/rails tailwindcss:build` antes de abrir a tela ou
rodar spec que renderiza layout. Cobertura mínima 90%.

## Decisões que não se deduzem do código

- **Produto (vendas)**: passo novo da primeira configuração = classe em
  `app/services/onboarding/steps/` (`save` → nil, `:stay` ou erro) + nome em
  `Onboarding::STEPS` + partial `web/onboarding/steps/_<key>`; estado em
  `tenants.settings["onboarding"]`. Sem ninguém cadastrado, tudo leva à
  primeira configuração; dono sem local também, até concluir ou pular.
  **Texto de tela novo vai para `config/locales/web.{pt-BR,en,es}.yml`** (o
  `spec/i18n_spec.rb` exige as mesmas chaves); idioma da pessoa em
  `users.dashboard_prefs["locale"]`. Não há plano nem limite por instalação
  (repo público e aberto): nada de checar licença ou assinatura.

- **Papéis** (`User::ROLES`): `owner` (Dono: tudo, inclusive chaves de
  integração, zerar e convidar administrador), `admin` (Administrador:
  convida membro, vê os avisos da empresa, usa a IA), `member` (Membro).
  Dono e administrador da empresa são `owner` em todos os locais.
- **Integração só do Dono** (`Plugin.owner_only?`, issues#319): o plugin que guarda chave de outro produto da
  suíte (o **Meu Gestor**, `MeuGestorPlugin`) só se conecta, edita e desconecta com `User#owner?`; o `:manage` do
  local não basta (checado no `Web::IntegrationsController#owner_only!`). O chamado sai pelo `MeuGestorCallJob`,
  à parte do aviso do alerta, e só na regra com `maintenance_call` ligado (ver `docs/integracoes.md`, "Meu Gestor").
  A volta (issues#327) é por consulta: o `MeuGestorLookupJob` (5 em 5 min) fecha o alerta do chamado concluído ou
  cancelado lá por `Alert#close_from_gestor!` (`closed_source = "meu_gestor"`, `closed_outcome`, `closed_by_name`),
  e o callback do `Alert` não devolve evento ao Gestor nesse caso.
- **Movimento da loja no Meu Gestor** (`MeuGestorTrafficPlugin`, issues#325): integração à parte da dos chamados,
  configurada por **técnico ou dono** do local (não é `owner_only?`): endereço (vem `https://meugestor.minhasuite.com`),
  chave `foot_traffic:write` (cifrada, nunca em tela/log), loja de destino lida do `GET /api/v1/stores` do Gestor e os
  pontos que contam (`FootTraffic.kind`: linha ONVIF, pessoa ONVIF/DVR, helper Contador; movimento comum com aviso de
  contagem inflada). `FootTraffic.record` (em `Automations.primitives`, só valor fresco) soma em `FootTrafficHour`
  (banco, por integração e hora do fuso do local; entra no Zerar e no exportar). O `tick` aos 3 min de cada hora põe o
  `MeuGestorTrafficJob` na fila: horas fechadas das últimas 48 h (desde o último envio bom, até 7 dias, lotes de 200),
  zero inclusive, `starts_at` ISO com offset; sombra não manda; falha vai para `last_error` (Saúde), sem push.
  Só número sai da instalação: nada de imagem, rosto nem identificador.
- **Horário da loja do Meu Gestor** (`MeuGestorHoursPlugin`, issues#329): técnico ou dono; chave `people:read` ou
  `shifts:read`, loja do `GET /api/v1/stores`. Cria o aparelho "Horário da loja" com **Loja aberta** (`onoff`,
  `writable: false`) e **Feriados da loja** (`calendar`, só `closed_days` com `reason: "holiday"`). O
  `MeuGestorHoursJob` (aos 7 e 37 min, no Sincronizar e ao salvar) lê `/stores/:id/opening` de hoje a hoje+30 e guarda os
  intervalos ISO e o `valid_until` em `settings["opening"]`; o `tick` vira o ponto só pelo guardado (nunca HTTP no tick).
  Sem horário no Gestor ou com a janela vencida o ponto fica **indisponível com valor nil**, nunca `false` (o
  `StateCondition` compara só o valor: `false` dispararia o alarme com a loja aberta). `docs/integracoes.md`.
- **Papel por local** (`SiteMembership::ROLES`, crescente): guest < operator <
  resident < technician < owner. Ver: qualquer; cadastro: technician+; local e
  membros: owner; comando conforme o risco do ponto (normal guest+, sensitive
  operator+, critical resident+). Sem papel = 404. Mesma regra na web e na API
  (`SiteAuthorization`). `expires_at` vencido = sem acesso (apaga o papel inteiro); `area_ids` ainda
  não restringe nada.
- **Acesso técnico temporário** (issues#133, `SupportAccess` + serviço `SupportAccesses`): o Dono (só `owner?`,
  web em Pessoas → pessoa e `GET/POST/DELETE /api/v1/support_accesses`; o `/sites/:id/members` não muda) libera
  a pessoa como `technician` nos locais escolhidos por 1/4/24/72 h ou até uma data em até 30 dias; nunca para
  administrador, dono ou desativado; uma ativa por pessoa. Fica em tabela própria (`site_ids`, `expires_at`,
  `revoked_at`, `warned_at`, `ended_at`), **não** no `site_memberships.expires_at`: papel efetivo = o maior entre o
  da `SiteMembership` ativa e `technician` com liberação ativa, e no fim volta o que a pessoa tinha (mudar o papel
  à mão no meio não mexe na liberação). O prazo vale a cada pedido, sem job: `Site#role_for`, `Site.visible_to`,
  `Maps.allowed?`, `User#dashboard_ids_for` (todos os painéis), `client_mode?`/`reader?` (sai do modo cliente) e
  `Logbook.people` leem a liberação; leitura nova de `SiteMembership.active` que decide acesso precisa ler também.
  `SupportAccessSweepJob` (a cada minuto) só cuida do resto, uma vez cada (update condicional + `dedup_key`): aviso
  de 15 min para quem liberou (`support:<id>:warn`), no vencimento AuditEvent `support.expire` (sem usuário), /cable
  derrubado (`remote_connections...disconnect`) e aviso para quem liberou (`support:<id>:end`) e para o técnico
  (`support:<id>:end:user`). Encerrar = `revoke!` (AuditEvent `support.revoke`, /cable derrubado, aviso ao
  técnico); liberar = `support.grant`. Diário: fonte "Acesso técnico" (`Logbook::Sources::Support`, só o dono).
  Aviso no topo pelo `web/shared/_support_banner` (dono: cada liberação; técnico: o próprio prazo). Na instalação
  de cliente, a conta do integrador é `member` sem papel fixo e só entra assim (`docs/PROPOSTA-integrador.md`).
- **Modo cliente** (issues#126, `User#client_mode?`): papel ativo em algum local e todos abaixo de técnico
  (viewer, guest, operator, resident); dono e administrador da instalação nunca, sem papel nenhum também não, misto
  (técnico em algum local) não. O Leitor (`reader?`, só viewer) é um caso dele e continua valendo para o que só ele
  não pode (comandar). **Some:** do menu da web Diário, Histórico, Mapa, Presença, Energia e Alertas (o fim vira
  "Conta"; avisos e alertas seguem no sino); de Configurações Locais, Painéis, Saúde dos aparelhos e Sistema
  (`SettingsNav`); da busca o que leva a tela fechada (`Search.open?`). **Fecha** (lista de liberação `ClientMode`,
  `ClientModeGate` na web e na API, e `AppScreen.allowed!` na `/screen`): web volta ao Início com
  `flash.client_mode_only`, API e `/screen` dão 404. **Fica:** painéis e widgets, comando de ponto (papel x risco),
  página do ponto, câmeras, cenas (listar e acionar), assistente, avisos e alertas, Energia e Pessoas/Mapa pelo
  papel (só saem do menu; o painel leva por aba-link), conta, push e o próprio celular. Tela nova de cliente = linha
  em `ClientMode::WEB`/`API`. O app lê `client_mode` do `GET /me` e só obedece. Painel do cliente: o pronto "Casa do
  cliente" (`docs/dashboards.md`) com "Quem vê". Na casa piloto, quem precisa do modo completo passa a técnico no local.
  Nome técnico (chave do ponto, driver, id externo, nome técnico do canal) some pelo **papel no local**
  (`Sensitive.reveal?`, técnico+), não pelo modo: o `Dashboards::Cache` guarda o painel por papel.
- **Pontos**: `key` única no local (gerada `dispositivo.ponto`); `options` é
  lista de rótulos; os filhos do local caem por cascade no banco (sem
  `dependent:`). `devices.driver` fica no dispositivo até as integrações (F3).
- **Sem "empresa" na tela (F8d)**: o tenant continua por dentro
  (`acts_as_tenant`), mas a interface fala em "instalação". Não existe mais
  entrar em outra empresa (`Companies::Join` e `company/join` saíram).
- **Configurações (F8d)**: `/configuracoes/{paineis,pessoas,chaves,sistema,conta}`
  com subnavegação (`web/settings/_frame`). Pessoas: o dono cria a conta
  (e-mail + senha inicial) ou gera um **link de convite** de uso único, 7 dias
  (`Invite.generate!` → token em claro só na resposta; `/convite/:token`
  público cria a conta na instalação com `site_id`/`site_role`). Pessoa
  desativada (`users.disabled_at`) não entra na web, na API nem por chave; o
  dono não se desativa nem se remove. Link e chave aparecem só na resposta
  (form com `turbo: false`), nunca em flash.
- **Cadastro só por convite** (issues#145, `Signup`): depois do primeiro dono, `/criar-conta`,
  `POST /api/v1/auth/signup` e Google sem conta nem convite não criam instalação (403
  `signup_closed`); `OPEN_SIGNUP=true` reabre (só instância de teste: a demonstração da VPS sobe
  com `"false"` fixo desde a parte 3, issues#158). Trocar a senha revoga os tokens do app
  (`User#revoke_app_tokens!`; no app, menos o do aparelho). `ma_remember` e a sessão levam Secure só
  quando o pedido é https (a casa atende http na LAN). Revisão de segurança, escopo,
  ambiente (`bin/rails seguranca:ambiente` / `seguranca:zerar`) e checklist em `docs/seguranca.md`;
  achado **aberto** nunca entra neste repo público: vai para
  `minha-infra/runbooks/minha-automacao-seguranca.md`.
- **Sessão web = registro revogável no servidor** (issues#159, `WebSession`): o cookie de sessão
  (`session[:sid]`) e o `ma_remember` (`"s"`) levam só um token aleatório; a tabela guarda o digest.
  Sem registro ativo, nem a sessão nem o lembrado entram (web e `/cable`). **Sair** revoga só a do
  navegador (o tablet da parede e os outros aparelhos seguem); **desativar, reativar e trocar ou
  redefinir a senha** revogam todas da pessoa (callback do `User`). Cookie de antes da tabela (sem o
  token) entra uma vez e ganha registro, por `WebSession::LEGACY_GRACE` (30 dias) depois do primeiro
  registro: a atualização não desloga ninguém. Entrar = `sign_in!` (cria o registro); nunca grave
  `session[:user_id]` à mão. O token do app e o `AppScreen` não passam por aqui.
- **IP real = `TRUSTED_PROXIES`** (issues#159): lista de CIDR dos proxies que podem dizer o IP pelo
  `X-Forwarded-For`; padrão `127.0.0.0/8,::1,172.16.0.0/12` (rede do Docker: túnel SSH pela porta
  publicada, cloudflared, Caddy da VPS). 10/8 e 192.168/16 **não** são proxy: pela LAN o IP é o da
  conexão. O `TrustedProxyHeaders` (lib/middleware) tira os cabeçalhos de proxy antes do `RemoteIp`
  quando o `REMOTE_ADDR` não é confiável (o Rails aceitaria), e o Rack::Attack conta pelo `remote_ip`
  do ActionDispatch, nunca pelo `req.ip` do Rack. Proxy novo na frente (outro Docker, outra rede) =
  pôr a faixa dele na variável, senão todos os pedidos saem com o IP do proxy e travam juntos.
- **Avisos de acesso incomum** (issues#147, `SecurityWatch`): entrada de rede + aparelho novos (`sign_in!` na web e
  `AuthController#issue` na API; a primeira só aprende), falhas de login repetidas, chave de integração de rede nova
  ou parada há 30 dias e rajada de comandos críticos viram aviso (`Notifier`, tag `seguranca:<regra>`) + AuditEvent
  `security.<regra>` (Diário, fonte "Segurança"; `security_24h` no resumo do integrador). **Só avisa**, nunca barra;
  erro no vigia é engolido. Entrada nova = `sign_in!(user, method:)`; refaz sessão de quem já estava dentro com
  `watch: false`. Regras, limites (`tenants.settings["security"]`) e limites conhecidos em `docs/seguranca.md`.
- **Código do 2FA travado por pessoa** (issues#159, `Mfa::Attempts`): além do limite por IP, 10
  códigos errados (TOTP ou recuperação) em 15 min, de qualquer IP, recusam o código por 15 min (web
  `POST /entrar/codigo` e API `auth/login` com `otp`). Trava **só** o passo do código: senha e
  passkey seguem. API travada = 429 com o mesmo corpo do Rack::Attack (`Rack::Attack::RATE_LIMITED_BODY`).
  Ao travar, aviso (`Notifier.notify!` com `dedup_key`) para a pessoa e para os donos. Desafio da
  passkey sempre no servidor (`Passkeys.store_challenge`/`take_challenge`, uso único); a ponte do app
  (`/entrar/ponte`) só redireciona para o host do pedido, o `APP_HOST` ou o do acesso remoto.
- **`/cable` × acesso** (issues#157): pessoa desativada não conecta (sessão nem token) e
  `User#disable!` derruba as conexões dela; `ApiChannel#command` relê a pessoa a cada comando;
  `PointsChannel` e `ApiChannel` conferem o papel de novo a cada minuto (`recheck_access!`) e param
  o stream do local perdido. Canal novo que assina local segue o mesmo. Endpoint de alimentação de
  serviço (`bluetooth/advertisements`, `dhcp/leases`) é da chave `write`; sem chave, técnico+ ou
  administrador, nunca qualquer papel.
- **Chave de integração** (`ServiceApiKey`): `site_ids` (obrigatório) +
  `scopes` read/command/write. Controller da API libera ação para chave só via
  `key_actions` ({ação → permissão}); `authorize_site!` da API dá 404 em local
  fora da chave e `visible_sites` filtra listas. `POST /points/:id/value` só
  em ponto de dispositivo `virtual`. A **Minha Eva** usa uma chave comum só
  `read` ("Minha Eva (perguntas)", emitida pelo canal Minha Eva na troca do
  código e mandada à Eva com o endereço público; conta = `Tenant#eva_instalacao_id`)
  nas rotas `/api/v1/eva` (revogável em Configurações → Chaves; `conta`, `ferramentas`; só chave, Bearer = 403; só
  leitura, sem portão, fechadura, sirene, alarme nem ponto crítico;
  `Eva::Ferramentas`, `docs/api-integracoes.md`). Com `command` na mesma chave
  (`bin/rails "eva:comandos[ligar]"`), a Eva também comanda com cartão (issues#330).
- **Minha Eva comandando (issues#330, `docs/api-integracoes.md` "Comandar pela Eva")**: `comandar_ponto` e
  `acionar_cena` só criam o item (`EvaItem`, tabela `eva_items`, 10 min, teto de 10 pendentes por local) e devolvem
  o cartão; o comando sai em `POST /api/v1/eva/itens/:id/confirmar` pelo `Points::Command`/`Scene#activate!` com
  `source: "eva"` e o dono da chave como autor. **Bloqueio no servidor** (`Eva::Comandos#bloqueado?`, nunca no
  prompt): portão, fechadura, sirene, alarme, risco sensível ou crítico, aparelhos virtuais Automações/Scripts/Helpers
  (fora o `switch_as_x`) e cena que os toque. Nada do pedido em log (`argumentos`, `versao`, `motivo` filtrados).
- **Zerar / exportar / excluir**: tabela nova do domínio entra em
  `Accounts::WipeData::MODELS` (filhos antes dos pais) e em
  `Accounts::ExportData`.
- **Notificação** com `user` vai só para a pessoa; sem `user`, para dono e
  administradores (`Notification.for_user`, `SendPushJob`). Crie pelo
  `Notifier.notify!` (push + `dedup_key`).
- **Canais e push (Lote 1)**: canal do aviso = plugin em `Notifier::Channels`
  (`owns?`, `choices`, `label`, `capabilities`, `deliver`); transporte de push
  = módulo em `Push::TRANSPORTS` (`Browser` = Web Push, `Fcm` só para `android`/`ios`, `Tv` = a TV pelo
  /cable, minha-automacao-app#30: `DeviceToken` `tv` com o id de instalação, `TvChannel` com stream por aparelho,
  "Mostrar na TV" = `device_tokens.show_on_tv` em Meus aparelhos, `clear` quando o aviso é lido em outro
  aparelho pelo `after_update_commit` do `read_at` e à mão nos `update_all`; `docs/push.md` "Avisos na tela da
  TV"; a TV recebe o que a pessoa logada recebe, então conta de membro não recebe os avisos da casa), com
  `capabilities` (`Notifier::FEATURES`): `Push::Message#to_h` corta o que o
  transporte não suporta. Nada de `case` por canal. Resposta de botão: uma vez
  (`responded_at`), token assinado por notificação + pessoa no service worker
  (`POST /push/resposta`), evento `notification_action` por
  `Automations::Triggers.event` (gatilho com `event` no plugin e espera
  `kind: "event"` no motor). Web Push exige https (servidor da casa: só pelo acesso
  externo) e as chaves `VAPID_*` (`bin/vapid-keys`; nunca no repo). Nunca
  mande push de teste para o celular de alguém: teste com navegador headless.
  Avaliar alerta (Correto/Falso alarme, `docs/push.md` "Avaliar alertas"): ids do sistema `ma-ia-*`
  (`Notification::EVALUATIONS`; id próprio nunca começa com `ma-`), desviados no `respond!` para
  `evaluate!` → `data["evaluation"]` (uma vez, independente de `responded_at`) + linha no conjunto
  `ia_retornos` do local (`Notifications::Evaluation`); filtro `evaluation=pending`; parte `Feedback`
  do resumo (Section com `url:`).
- **PWA no iPhone (`docs/pwa.md`)**: manifesto/service worker/sem conexão pelo `Web::PwaController` (SW
  com `VERSION`, guarda só `/sem-conexao`; nada da casa em cache), instalar em Meus aparelhos `#instalar` + aviso
  no Início só no Safari do iPhone (`controllers/pwa/platform.js`), selo do ícone pelo `unread` do Web Push
  e `<meta name="ma-unread">`, `viewport-fit=cover` com a área segura da gem, barra de status `default`
  (decidido), login lembrado pelo cookie cifrado `ma_remember` (30 dias, escrito só ao entrar/sair; pessoa, pedaço do
  digest da senha e o token da mesma sessão web do servidor, `WebSession`: Sair, desativar e trocar a senha
  derrubam) e
  `allow_browser` com Safari 16.4.
- **Menos ruído nos avisos (aberto/fechado, `docs/push.md` "Menos ruído")**: nível =
  `data["priority"]` (crítico fura silêncio e "silenciar", nunca junta); juntar = `merge_key`/
  `merge_s`/`merge_subject` no `data` (`Notifications::Merge`; regra de aviso por padrão com a
  janela da instalação, ação "Avisar" só com `merge`); silêncio = `quiet_scope` (:person/:house)
  no plugin do canal + janelas em `users.dashboard_prefs["notifications"]` e
  `tenants.settings["notifications"]`; silenciar = `Notification#mute_key` (+ botão `ma-mute` no
  push); crítico insiste (issues#120) = `Notifications::Repeat` + `CriticalRepeatJob` (reenvia o push da mesma
  notificação a cada `critical_repeat_s` até `critical_repeat_max` da casa, carimbo `data["repeat"]`; nunca o
  alerta, que repete pelo `Alert`), parado pelo `read_at`: o crítico leva o token sem botões e o toque no corpo
  (e o fechar, na PWA) manda `ma-read` (`Notification::READ_ACTION`, só lido); "só no resumo" =
  `prefs["informative"] = "digest"` (`Notifications.digest_only?` no `Push.deliver`, só normal de
  `DIGEST_KINDS`) + parte `Informative` do resumo; níveis na tela = Informativo/Importante/Crítico
  (valores gravados iguais); parte nova do resumo diário = classe em `Notifications::Digest::SECTIONS`; a parte "Diagnóstico"
  (issues#137) só lê `digest_diagnoses` (hoje ou ontem), gravada pelo `DigestDiagnosisJob` (5:10, uma chamada
  de IA por local, origem `resumo`) quando `tenants.settings["ai"]["diagnosis_enabled"]` (desligado por padrão;
  `Notifications::DailyDiagnosis`); parte nova do
  relatório mensal (`/notificacoes/resumo-mensal`, issues#132) = classe em `Notifications::Monthly::SECTIONS`
  (mesmo molde, montada pelo `Digest.build(range:, sections:)`; só contagem/agrupamento no banco).
- **Relatório mensal por e-mail (issues#152)**: um por instalação (não por usuário), em
  `tenants.settings["notifications"]["monthly_email"]` (`enabled`, `at`, `to` com 1 a 5 e-mails, `sent` = último
  "AAAA-MM", gravado com `tenant.with_lock` antes do `deliver_later`); só administrador muda, validado antes de
  gravar (`Notifications::MonthlyEmail`, inválido = nada salvo). Cobre todos os locais (`Monthly.build_for_house`),
  idioma do dono ativo mais antigo. PDF no servidor sem navegador: gem `prawn` (Ruby puro) com a Manrope em
  `vendor/fonts` (acentos); `pdf-reader` só nos testes. Detalhes em `docs/push.md` ("Relatório mensal").
- **`response_variable` e `continue_on_error` (Lote 1)**: ação que devolve
  dados declara `returns` e chama `respond`; a variável é objeto (Liquid
  `{{ r.x }}`, dentaku `r.x`, `lista.count`). Toda ação fora as de controle
  (`control?`) aceita `continue_on_error` (passo "erro tolerado").
- **IA da instalação (Lote 2)**: provedor = classe em `app/services/ai/providers/`
  (`Ai::Providers::Base`: `describe` com `capabilities` e `complete`) + nome
  em `Ai::PROVIDERS`. Não há IA da suíte (chave em env): chave do usuário em `AiAccount.api_key`
  (`encrypts`), nunca na tela, no log ou no `.env`. Toda chamada passa por
  `Ai::Request` (conta, limite `Ai::Budget`, capacidades) e vira um `AiCall`
  sem prompt nem resposta. Ollama pelo `SafeHttp` (IP da LAN em `http_allow`).
  Spec nunca chama provedor de verdade (WebMock ou provedor falso por
  `stub_const`). Falha passageira (`TransientError`) tem nova tentativa com espera no `Ai::Request`
  (`BACKOFF` por origem, `retry-after`), corte no `max_tokens` (`TruncatedError`; o raciocínio conta)
  tenta com o dobro; o `AiCall` guarda `attempts` e `detail` (status/tipo, nunca o corpo); nos specs a
  espera é `Ai::Request.sleeper` (zerada em `spec/support/ai_retry.rb`). `docs/ia.md`.
- **Dados (Lote 2)**: `Dataset`/`DatasetRecord` por local; consulta pelo
  `Datasets::Query` (tipo em `Datasets::AGGREGATES`, filtro em
  `Datasets::OPERATORS`), nunca SQL do usuário. Gravar refaz os helpers
  Consulta pela `address.sources` (= id do conjunto). Campo de select com
  opções vindas de registro: `options: -> { ... }` e `fd.choices`.
- **Credencial vazia = feature desligada:** Google, FCM, R2, meulog, SMTP.
- **Cofre de segredos** (issues#146, `docs/segredos.md`): Configurações → Segredos e `GET /api/v1/system/secrets`
  (só o dono, regra da Fila) listam os segredos sem valor; origem nova = classe em `Secrets::SOURCES`; variável
  nova do `.env` = linha em `config/secrets/server_env.list` (a mesma do `bin/ma-env`); segredo novo no banco =
  `include SecretRotation` + `secret_attribute` e a coluna `secret_rotated_at`. Troca guiada só com teste de
  leitura de uma tentativa (`secret_test` no driver), nunca comando; erro passa pelo `Secrets.sanitize`.
  Variável do `.env` com troca automática = marca `auto` (e `service_key` se for `ServiceApiKey`) na lista
  (`Secrets::ServerRotation`, `bin/ma-rotate`; docs/segredos.md, "Troca automática").
  **Diagnóstico usa `bin/ma-env`** (na casa, `./ma-env` na pasta da instalação), **nunca** `env`/`printenv`/
  `docker inspect`/`cat .env` mostrando valores, nem em sessão de suporte.
- `encrypts` exige `AR_ENCRYPTION_*` em produção (dev/teste derivam do
  `secret_key_base`).
- **Comandos (F2)**: `Points::Command.call(point, cmd, value, source:)` valida
  (422 antes de criar), cria o `Command` e roda o `ExecuteCommandJob`: na hora
  no driver `virtual`, na fila nos outros. API responde **202** com o
  comando. Status `pending → sent → confirmed | failed | expired` (na fila há
  mais de `Command::TTL` = expira, não executa) e `skipped`. Driver novo = classe com
  `execute(point, command, value)` em `Drivers::REGISTRY` [+ `execute_group(points, …)`
  se entrega vários pontos numa chamada].
- **Confiabilidade** (`docs/confiabilidade.md`): repetir só com
  `Transient.retryable?` (conexão que nem abriu ou 429/5xx marcado com
  `Transient::Busy`; ponto crítico só a conexão); erro de rede novo de
  cliente = embrulhe dentro do `rescue` (a `cause` fica) ou inclua
  `Transient::NotSent`/`Busy`, nunca repita `ReadTimeout`. Tuya local ligado à
  conta cai na nuvem quando não tem IP ou a conexão nem abriu (`NotSent`); depois
  de algo sair, o erro sobe. O reparo das 07:30 tem o passo `probe` (sonda da
  sub-rede, uma por instalação por dia) para o IP que o DHCP trocou. O comando volta a
  `pending` (`attempts`) e o `ExecuteCommandJob` se reagenda dentro do TTL;
  push repete só o aparelho que falhou (`deliver_some`). Alexa: vários
  `alexa:<ponto>` da mesma conta = um `announce` (`call_group`, `batch_id` =
  líder; canal com `deliver_all`/`speak_all`). `source: "automation"` em
  aparelho sem sinal há `dead_device_hours` (24) = `skipped`, sem driver;
  pessoa sempre tenta. Ajustes em `tenants.settings["reliability"]`. Recorrente
  própria no bloco "confiabilidade" do `config/recurring.yml`.
  Estado real: conferência da nuvem Tuya a cada 10 min no `CloudListener`,
  "Redefinir estado" (`Points::Reset`, técnico+, AuditEvent; releitura não
  desfaz até o aparelho empurrar) e sensor aberto além de `address.stale_open_s`
  = qualidade `stale` + um aviso (`Points::Stale`).
- **"Por que isso aconteceu?"** (issues#125): comando novo de origem interna passa
  `origin_kind`/`origin_id` ao `Points::Command.call` (`Command::ORIGIN_KINDS`: cena, agenda,
  desligar automático, helper; com `run:` e sem origem, vira `automation` sozinho, e a cena acionada
  por automação recebe o `run:`). A explicação sai só do `Points::Why` (janela `WINDOW` = 30 s pelo
  `sent_at`/`created_at`, status `sent`/`confirmed`, até 5 mudanças das `readings`), usado pela página
  do ponto (`/pontos/:id/por-que`), por `GET /api/v1/points/:id/why` e pelo app. Causa nova = chave em
  `Points::Why::CAUSES` (+ texto em `point_why.causes` nos três idiomas) e a regra em `ORIGINS`/`SOURCES`.
- **Valor novo de ponto só por `Point#report!`**: grava o ponto, a leitura
  (`history`/`deadband`/`interval`), o evento de qualidade e faz
  `broadcast_refresh_to(point)`. Comando não vira AuditEvent (a tabela
  `commands` é a trilha); cadastro e papel por local viram.
- **Histórico**: `readings` particionada por mês em UTC (`readings_AAAA_MM` +
  `readings_default`), por isso o banco é `db/structure.sql` (não schema.rb).
  `ReadingsMaintenanceJob` (3h) cria a do mês seguinte e aplica retenção (cru
  365 dias ou `retention_days`; comandos e eventos 365). `RollupReadingsJob`
  (hora em hora, :05) refaz as 3 últimas horas e os dias delas (dia de SP).
- **Tempo real**: Solid Cable no banco primário. Tela com ponto usa
  `turbo_stream_from point, channel: PointsChannel` (exige papel no local) e a
  mudança chega como *refresh* com morph: cada tela recarrega com o próprio
  papel do usuário.

- **Tuya local (F3)**: `Tuya::Protocol` (quadros, sem rede) → `Tuya::Connection`
  (TCP 6668, sessão 3.4/3.5) → `Drivers::TuyaLocal`. Dispositivo: `address`
  `{host, version, port}`, `external_id` = device_id, `credential` = local_key
  (`encrypts`); ponto: `address` `{"dps" => "1"}`, número = bruto × `scale` +
  `offset`. Sem tabela `integrations` (nada é compartilhado entre aparelhos;
  entra com o primeiro driver de conta). Importação:
  `rake 'tuya:importar[arquivo.json,Casa]'` (JSON de `core.config_entries` →
  `data.devices` do LocalTuya; área "Importados do HA"; idempotente por
  device_id; nome com portão/sirene vira risco crítico).
- **Ouvinte Tuya (`devices.listen`)**: o corte da F10 foi em 09/11/2026; o
  ouvinte é **ligado ao levar o aparelho da nuvem para a rede local**
  (`Tuya::GoLocal`, issues#416), salvo com o ajuste da instalação
  `tenants.settings["tuya"]["listen_on_local"]` desligado (quem ainda tem o
  LocalTuya do HA conectado: muitos aparelhos aceitam uma conexão só). Ouvinte
  que não conecta não derruba nada: o comando cai na nuvem e o MQTT da conta
  segue atualizando. Em teste, nunca ligue o ouvinte num aparelho real. Ele roda no
  processo worker (`SolidQueue.on_worker_start`, `TUYA_LISTENER=off`
  desliga), uma thread por aparelho, heartbeat 10 s, reconexão até 60 s; caiu
  = pontos `unavailable`. Com ele ligado o comando sai pela conexão aberta.
  Sem `listen`, o comando abre uma conexão curta (set + status). Exige um
  processo worker só (`JOB_CONCURRENCY=1`).
- **Primitivas (F4)**: `Point#report!` com valor novo chama
  `Automations.on_change` (auto-off, espelhamento, aviso, alerta; erro numa
  não para as outras; corrente síncrona até `MAX_DEPTH`). Valor que volta com
  a conexão (qualidade anterior ≠ good) não espelha nem avisa. Todo tempo
  (pulso, `max_on_s`, `for_s` do alerta, etapas) é job agendado no Solid Queue
  com carimbo (`changed_at`/`level`): sobrevive a reinício e job velho não age;
  agendas são `next_run_at` no banco + `RunSchedulesJob` a cada minuto
  (atrasada > 5 min é pulada). Espelhamento: sem ciclo além do par
  bidirecional (validação), não comanda destino já no valor, anti-eco por
  `commands.origin_point_id` (15 s). Comando de automação: `source:
  "automation"`, sem usuário. Canais: `Notifier.deliver!` (in_app + push);
  `alexa` entra lá na F8. Avisos e alertas vão para dono/administradores.
  "Ciente" (operator+) para o escalonamento; o alerta fecha quando a condição
  some (`auto_resolve`) ou no ciente (sem `auto_resolve`).
- **Dashboards (F5)**: JSON da §6 validado por `Dashboards::Schema` (à mão;
  tipo novo = entrada em `WIDGETS` + partial `web/dashboards/widgets/_<tipo>` +
  dado no `Resolver`). `definition` = publicada, `draft` = rascunho; publicar e
  voltar versão gravam `dashboard_versions`. Local sem dashboard ganha o
  automático (`auto`, regenerado a cada leitura até a primeira publicação).
  Tempo real: `Point#report!` manda `point_changed` (só o id) no stream
  `[site, :points]`; a tela recarrega os `turbo-frame[data-points~=id]` em
  `/paineis/:id/w/:widget_id` com o papel de quem vê. Widget nunca comanda
  direto: o botão vai para `PointsController#command` (papel x risco) e volta
  ao quadro. Painel padrão da pessoa em `users.dashboard_prefs`. **Mostrar em e painéis por pessoa
  (mobile-ajustes)**: `dashboards.show_in` (app/web/both; NULL = pelo nome, "Mobile" = celular) filtra a lista do
  app e o menu da web (`Dashboard.for_surface`); `site_memberships.dashboard_ids` (NULL = todos) limita os painéis
  da pessoa, e todo acesso passa por `Dashboard#visible_to?(papel, pessoa)` (sem a pessoa = só o papel);
  dono/administradores veem todos (`docs/dashboards.md`). **Aba-link** (`"link": "/energia"` na visão): atalho na
  faixa de abas, nunca abre como visão (`Dashboards.link?`/`pick_view`). **Temas**: só os prontos
  (`Dashboards::Themes::PLUGINS`; os da casa saíram da tela em 15/11/2026, a chave `u-…` antiga ainda resolve), e o
  tema da pessoa vale por inteiro em toda tela (`Themes.person` no layout). **Câmeras**: só sob demanda (issues#140):
  o `Cameras::Warmer` (segura o RTSP aberto no go2rtc) é opcional e só sobe com `CAMERA_PRELOAD=on`; o quadro da IA e do
  aviso vem do `Cameras::Still` (plugin → snapshot HTTP do DVR pelo perfil `snapshot` do `dvr.yml` → go2rtc); o `frame`
  devolve o quadro guardado recente na hora; a Saúde ("Câmeras e DVR") e o Sistema contam as conexões abertas
  (`Cameras::Load`, pelo User-Agent `MA-*` de cada consumidor). Caminhos que abrem RTSP: `docs/cameras.md` ("Sob demanda"). **Integrador** (`docs/PROPOSTA-integrador.md`): a instalação manda o resumo a cada 5 min (`Integrator::Report`, só contagens e situações, LGPD); URL/token pelo `.env` (`INTEGRATOR_URL`/`INTEGRATOR_TOKEN`, manda primeiro) ou pelo **registro por código** (issues#142: código de uso único, 7 dias, só o digest em `installations.code_digest`; `POST /api/v1/integrador/registro` gera token novo; `Integrator.register!` grava URL/nome/token cifrado em `storage/integrator.json` pelo `SafeHttp`, usado pelo passo `IntegratorStep`, por Configurações → Sistema e pela rake `integrador:registrar` do `install.sh` com `MA_CODIGO` (saída 0 ligada, 1 recusa de vez, 75 tentar de novo: `Integrator::Error#retryable?`); ligar/desligar só para o dono de servidor com uma empresa, `Integrator.manageable_by?`) e a central (`INTEGRATOR_HUB=1`, instância própria, nunca a de demonstração) mostra `/integrador`, avisa por `Integrator::Watch` (regra nova = linha em `RULES`) e segura versão (`installations.max_version` → `Updates::Auto.held?`); sinais vitais do servidor em `ServerVitals`. **Imagem pronta** (issues#156, `image/`, `docs/instalacao.md` "Imagem pronta para mini PC"): `image/build.sh <tag>` (mkosi num container, Debian 13, UEFI, imagens do compose sem `profiles` por `docker save`; o `mkosi.finalize` chama a `image/mkosi/conferencia-seguranca.sh`, comum às duas imagens, que falha se achar segredo, senha ou SSH no rootfs) gera o `.img.xz` do mini PC x86_64, que o job `imagem-sistema` (`imagem-sistema.yml`) anexa a toda estável `vX.Y.Z`; no primeiro boot `minha-automacao-primeiro-boot` (só sem `/opt/minha-automacao/.env`) cresce a raiz, faz `docker load` e roda o `install.sh` com a versão da imagem, e `minha-automacao-registro` lê o código do `minha-automacao-codigo.txt` da partição EFI (ou do tty1, 120 s, `minha-automacao-codigo-console`), espera o `/up`, chama a rake e só apaga o código no aceite ou na recusa de vez (sem rede, `Restart=on-failure`). Root bloqueado, sem senha nem SSH. Teste em VM: `image/testar-vm.sh`. **Raspberry Pi 4/5** (issues#164, `image/rpi/`, `docs/instalacao.md` "Imagem pronta para Raspberry Pi 4 e Pi 5"): `image/rpi/build.sh <tag>` roda o pi-gen (Lite 64 bits, commit fixo no `image/rpi/Containerfile`) com o estágio `stage-ma`, que leva **os mesmos arquivos** do `mkosi.extra` (lista `COMPARTILHADOS`; nunca copie um deles para `image/rpi/`): o que muda no Pi vai no `/etc/minha-automacao/imagem.conf` (`MA_BOOT_DIR=/boot/firmware`, `MA_CRESCER_RAIZ=0`, `MA_CONSOLE_SO_COM_TELA=1`), que os scripts leem. Disco sem loop device (`image/rpi/montar-disco.sh`), imagens arm64 por skopeo conferidas no build, partes comuns em `image/comum.sh`. arm64 na CI: `imagem-arm64.yml` (depois do CI/CD, `workflow_run`) junta o arm64 ao digest amd64 do build pela API do registro (`.github/scripts/ghcr-manifesto.sh`) e, na estável, chama o `imagem-rpi.yml` (release + `downloads.minhasuite.com/minha-automacao/rpi/rpi-imager.json`). A release sai antes do arm64: versão sem imagem para o processador não é falha (supervisor `code: arch_unavailable`, estado `unavailable` do `bin/ma-update`, `Updates::Unavailable`/`unavailable?`, sem `failed_tag` nem aviso, tenta na próxima janela). Ondas (issues#141): `installations.wave` (`pilot`/`all`) e a versão liberada por onda em `tenants.settings["integrator_waves"]` (`Integrator::Waves`); o `max_version` da resposta é a menor entre a da onda e `installations.max_version` (`Installation#released_version`), e ela vai junto com `technical_alerts` (`integrator`/`owner`, de `installations.technical_alerts_to_integrator`): com `integrator` e envio bem-sucedido há menos de 1 h (`Integrator.technical_to_integrator?`), `Health.alert!` (menos a `custom`), `ServerVitals.notify` e o resultado do `Updates::Auto` não avisam o dono. Regras do Watch da entrega: `offsite_missing`/`offsite_error` (erro; só com `offsite_configured` explícito no resumo, nil = desconhecido), `backup_late` só pela cópia fora de casa e `version_behind` (régua = versão liberada ou, sem freio, a maior da frota; início em `alerts["version_behind_since"]`, aviso depois de 7 dias; chaves de estado em `Installation::META_ALERTS`). Canais (issues#144): a onda é o grupo (Piloto/Cliente) e a resposta do resumo leva `channel` (`Installation#channel`); regra `channel` do Watch (atenção, depois de 15 min, início em `alerts["channel_off_since"]`); segredos (issues#161): resumo (schema 2) com `secrets` (contagens e `kind` fixo do cofre, até 50 pendências, nunca nome nem valor; `Installation#secrets` nil = sem dado), coluna Segredos na lista, seção Segredos na página do cliente e regra `secrets_expired` (atenção; a verificação `secrets` da Saúde fica fora da `health`); `installations.beta_runs` guarda o início de cada beta no piloto e as falhas dela (update do resumo schema 2 que voltou/falhou, `queue`/`health` abertos depois do início), poda de 90 dias no `Watch.tick`; `Integrator::Promotion` decide a beta apta (N em `tenants.settings["integrator"]["beta_days"]`) para o bloco "Canais" e o `GET /api/v1/integrador/promocao`. Acesso remoto pela central (issues#143, `docs/remote-access.md`): a central cria o túnel Cloudflare `ma-<nome>.minhasuite.com` (`Integrator::Tunnel`, `CloudflareApi`; `CF_*` só no ambiente da central), a resposta do resumo leva `"tunnel"` (`{url, token}`; `null` desliga, chave ausente não mexe) e a instalação liga pelo provedor `central` (`RemoteAccess::IntegratorTunnel`, abaixo do túnel manual e do token colado). Aparelhos homologados (issues#130): `config/homologacao.yml` (só dado, mudança por PR) lido e validado por `Homologacao`, tela `/integrador/aparelhos` (só leitura) e regras em `docs/aparelhos-homologados.md`; na dúvida, o status mais baixo. **Movimento do DVR**: `DvrEvents` (aparelho `go2rtc` com `address.events`, protocolo em `DvrEvents::PROTOCOLS`, hoje Intelbras/Dahua) acende o ponto "Movimento · <câmera>" em tempo real pelo ouvinte do worker (`DVR_EVENTS=off`), com qualquer dos três códigos (VideoMotion e os dois do SMD; mesmo id de sempre), e também "Pessoa · <câmera>" e "Veículo · <câmera>" só pelo próprio código (`address.dvr_event` person/vehicle, só com o SMD ligado no canal; issues#134). **Log do DVR** (issues#148, `docs/cameras.md` "Log do DVR"): motivo de cada reinício pelo `log.cgi`, com a conta de administrador só para o log (`address.log_username` + `devices.log_credential` cifrada, nunca a `credential`); leitor por fabricante = módulo + chave em `DvrLogs::READERS` (aberto/fechado, pela chave de `address.events`), de-para no `log_reasons` do `dvr.yml`; 20 últimos em `devices.log_state`; uma leitura a cada 5 min e pausa de 1 h depois do 401; o aviso da Saúde espera no máximo 15 s. **Pular quadro igual** no "Pedir à IA" (`skip_same`/`skip_threshold`, `Ai::FrameDiff`, referência no `Rails.cache` por automação + câmera): pulada = `AiCall` "skipped", fora de `charged` e do widget `ai_usage` (`docs/ia.md`).
- **Automações da DSL (F6)**: `definition` = publicada (roda), `draft` =
  rascunho do editor (pode ficar incompleto; a DSL é validada na
  publicação). Ações viram programa plano (`Engine#compile`); espera grava
  `pc`/variáveis em `automation_runs.state` e agenda `AutomationResumeJob`
  com `seq` (job velho não retoma). Gatilhos de ponto vêm do
  `Automations.on_change` (mesma regra de "valor que voltou com a conexão não
  dispara"); horário/sol pelo `RunSchedulesJob` a cada minuto. Laço: causa =
  execução na thread ou comando com `automation_run_id` no ponto há < 10 s;
  própria automação ou corrente > 3 = "laço evitado". Comando sempre por
  `Points::Command` (`run:`), nunca direto no driver. Notificação `kind:
  "automacao"`. O local Casa saiu da sombra (F10) no corte de 09/11/2026. Montagem por frase (issues#136) só pela IA da
  instalação e sempre no rascunho de uma automação nova e desligada (`Automations::Compose`; nunca publica).
- **Gatilho, condição ou ação nova (F8f)**: cada tipo é um plugin
  (`Automations::Block`) registrado em `Automations::TriggerTypes::PLUGINS`,
  `ConditionTypes::PLUGINS` ou `ActionTypes::PLUGINS`; **nada de `case` por
  tipo** no motor, no disparo, na validação ou no editor (eles perguntam ao
  plugin). Tipo novo = classe (`describe key:, label:, fields:, defaults:`,
  `rules`, e `fires_on_change?`/`holds?`/`clock`+`due?` no gatilho,
  `check(ev, c)` na condição, `call(engine, path, node)` [+ `compile`,
  `commanded_point_ids`] na ação) + nome em `PLUGINS` + spec. Passo a passo
  em `docs/automacoes.md`. Tipo de campo novo é que mexe no `Validator`, no
  `Editor#cast` e em `web/automations/_field`.
- **Scripts (F8f)**: `Automation` de `kind: "script"` (`site.scripts`;
  `site.automations` só traz `kind: "automation"`): só ações, `fields`
  (campos tipados; `$nome` = ponto do campo), mesmas versões/modos/trace.
  Cada script tem um ponto de capacidade `script` (comando `run`) no
  dispositivo virtual "Scripts" (`Scripts`, fora da lista de dispositivos):
  é o botão do painel e o que a Alexa (F9) vai expor. Ação `script` chama
  com campos (execução própria, `cause_run`, laço barrado). API
  `/api/v1/scripts` (`run` exige o papel do risco dos pontos do script e dos
  campos; chave com `command`).
- **Blueprints (F8f)**: `Blueprint` (inputs tipados + DSL com
  `{"!input": k}`); prontos em `config/blueprints/*.json`
  (`Blueprints.sync_builtin!`), importados do HA por
  `Blueprints::HaImport` (o que não converte vai para `unsupported` e
  aparece na tela). Mudar inputs/definition/mode sobe a versão e refaz só o
  **rascunho** das automações ligadas (aviso no editor). Criar por blueprint
  com ponto crítico fica no rascunho.
- **Cenas (F8f)**: "Capturar estado agora" (`Scene.capture`) só lê; modo ao
  vivo (aplicar ao salvar) desligado por padrão. Nunca acione cena real de
  teste.
- **MQTT (F8)**: `Drivers::Mqtt` (endereço do ponto `{topic, json_path,
  command_topic, payload_on, payload_off}`; número com `scale`/`offset` via
  `Point#from_raw`/`to_raw`) e `Mqtt::Listener` no worker (só com `MQTT_URL`;
  assina os tópicos dos pontos a cada 30 s, caiu = pontos `unavailable`,
  reconexão até 60 s). Comando só publica; o eco do estado atualiza o ponto.
  Broker e senha são do servidor (`.env`), por isso não há tabela
  `integrations`: credencial de aparelho continua em `devices.credential`.
- **zigbee2mqtt (F8, aplicativo desde a F8g)**: app `zigbee2mqtt` do catálogo,
  não instalado até o coordenador USB chegar. Descoberta: `zigbee2mqtt/bridge/devices` (retido) →
  `Mqtt::Z2m.discover!` (dispositivo por `ieee_address`, ponto pela
  propriedade, chave `nome_z2m.propriedade`; exposes binário/numérico/enum/
  texto → onoff, contato, movimento, problema, medição, dimmer, setpoint,
  enum, evento). Local: `Z2M_SITE_ID` ou o único local do servidor.
  **Para ligar:** coordenador USB = `ls /dev/serial/by-id/` no servidor e esse
  caminho em "Coordenador USB"; coordenador pela rede (Sonoff Dongle Max, SLZB-06)
  = `tcp://IP:6638` em "Coordenador pela rede" (vale no lugar da USB). Tipo `ember`
  para EFR32 (ZBDongle-E, Dongle Max), `zstack` para CC2652 (ZBDongle-P). Frontend do z2m
  em `:8080` com `Z2M_FRONTEND_TOKEN` do `.env`. Parear pelo assistente (abaixo) ou pelo frontend.
- **Pareamento e rede (aberto/fechado, `docs/integracoes.md` "Zigbee")**: ponte que pareia =
  adaptador `< Pairing::Adapter` devolvido por `pairing_bridge` no plugin de integração (hoje
  `Mqtt::Z2m::Bridge`); telas `/locais/:id/parear/:protocolo` e `/rede/:protocolo`, sugestão
  (`Pairing::Suggest`), saúde (`Pairing::Network`) e mapa SVG (`Pairing::MapLayout`) não sabem de z2m.
  Estado em `pairing_bridges`/`pairing_joins`, gravado só pelo ouvinte. Nome do aparelho da ponte:
  renomear aqui publica o rename no z2m (`Pairing.renamed`, pendente em `address.rename_to` até
  confirmar; a descoberta não sobrescreve e marca `bridge_naming`). Spec só com `FakeMqttBroker`.
- **Câmeras (F8; Lote 3 em `docs/cameras.md`)**: plugin `CameraPlugin` para
  câmera avulsa (RTSP colado, usuário/senha tirados da URL; ou ONVIF com
  perfis e ponto `motion` por PullPoint no `Onvif::Listener`,
  `ONVIF_LISTENER=off` desliga). Dispositivo `go2rtc` (`address` {scheme?, host, port, username, onvif_port?},
  `credential` = senha) e um ponto `stream` por canal (`address` {path};
  use o substream e RTSP/TCP, padrão do go2rtc: o DVR Hikvision entrega H.264
  quebrado no main). O go2rtc sobe sem config; `Go2rtcSyncJob` (a cada minuto)
  põe os streams pela API (nome = id do ponto). Usuário sem senha fica de fora
  (o DVR bloqueia com senha errada). O navegador só fala com o Rails:
  `GET /cameras/:id/quadro` (JPEG, último guardado em `tmp/snapshots`, 3 s de
  reaproveitamento, nada no histórico) e `POST /cameras/:id/ao-vivo` (oferta
  SDP → go2rtc → resposta), qualquer papel no local. Mídia WebRTC na 8555
  (tcp/udp) anunciada em `APP_HOST`. Sem `GO2RTC_URL` (VPS) o widget mostra
  "Sem conexão". Importação: `... | rake 'go2rtc:importar[Casa]'` com o JSON
  na entrada padrão (senha nunca em arquivo nem argumento).
  Widget `camera` com `autoplay: true` abre o WebRTC sozinho quando visível (limite
  `autoplay_max`/`CameraWidget::AUTOPLAY_MAX` por página; `docs/dashboards.md`). Modo leve (app#29): widget
  `mode: "still"` ou aparelho com `PanelDevice#camera_lite` = foto a cada `snapshot_interval` (5 s), nada sozinho,
  ao vivo tocado um por vez sem WebRTC (web MSE/HLS, app HLS); `Dashboards::CameraMode` depois do cache, e
  `meta.camera_mode` em `/api/v1/sites/:id/cameras`. Sem ele, tudo como antes. `sound`/`talk` no
  card: som do ao vivo e Falar (o servidor decide `data.talk`; áudio gravado vira WAV em `Cameras::Talk`,
  web `POST /cameras/:id/falar`, app `/api/v1/points/:id/talk`). Visão com `visible_if` (só `role`/
  `screen`/`device`, `Dashboards::VIEW_VISIBILITY`): papel some do JSON; tela some a aba e a web troca
  sozinha (`view-fallback`) para a primeira aba da tela (`docs/dashboards.md`).
- **Câmeras fora de casa e DVR (cameras2, aberto/fechado, `docs/cameras.md`)**: sem vídeo
  WebRTC em 4 s o cliente cai para o MSE do go2rtc por WebSocket pelo Rails
  (`/cameras/:id/mse`, Rack hijack + `Cameras::WsProxy`, mesma origem) ou HLS com link
  assinado (`Cameras::HlsToken`, app pelo `video_player`); vagas por pessoa em
  `Cameras::Streams` (`CAMERA_STREAMS_PER_USER`). Reprodução do DVR por perfil de fabricante
  = bloco em `config/device_maps/dvr.yml`; lista de gravações = módulo em
  `Cameras::Timeline::FINDERS` (Dahua `mediaFileFind.cgi`, ISAPI). Stream `pb_<hex>` com dono
  no cache, tirado pelo sync. Tela `/cameras` (grade, câmera com troca rápida e linha do
  tempo); API `/api/v1/sites/:id/cameras`, `/cameras/:id/{hls,timeline,playback}`.
- **Xiaomi (F8)**: protocolo local miIO/MIoT (UDP 54321) em `Miio::Protocol`
  (quadros, sem rede) → `Miio::Client` → `Drivers::XiaomiMiot`. Nada passa pela
  nuvem: o `xiaomi_home` do HA usa OAuth e girar o token dele derruba o robô no
  HA. Dispositivo: `address` {host, model}, `external_id` = did, `credential` =
  token do aparelho (hex, de `.storage/xiaomi_home/miot_devices/*.dict` do HA).
  Ponto: `address` {siid, piid, role, map?}; o `vacuum` leva `actions`
  ({comando → [siid, aiid]}) e `rooms` ([{id, name}] do mapa; junção de
  cômodos no app troca ids: reimporte). Modelo dos pontos em `Miio::Vacuum`
  (X20 Max `xiaomi.vacuum.d109gl`); o robô nasce com leitura a cada 60 s;
  comando lê de novo no fim. `clean_rooms` grava
  só os ajustes que mudaram e manda os ids como texto ("5,45", ação 2.16).
  Importação: `... | rake 'xiaomi:importar[Casa]'` (JSON na entrada padrão).
  Robô: só leitura de teste; nada de limpar, voltar, lavar, secar, esvaziar.
- **Alexa (F8; login próprio no Lote 3)**: `Alexa::Auth` faz o login como o
  app Alexa (PKCE no navegador da pessoa, ela cola o endereço final com o
  código; `/auth/register` → refresh token + cookies; `refresh!` por
  `/ap/exchangetoken/cookies`). Senha e 2FA nunca passam pelo servidor;
  credenciais = {cookies, refresh_token, serial}, cifradas. O cliente renova
  uma vez no 401/403 (`renew:`). Spec só com WebMock; nunca use login,
  cookie ou token do HA nem fale numa Echo de teste. Antes (ainda vale como
  modo avançado): `Alexa::Client` (API não oficial do app, `alexa.amazon.com.br`,
  cookies de sessão já logada + cabeçalho csrf) →
  `Drivers::Alexa` (`announce`/`speak` em ponto `speaker`). A conta é
  `Integration` (`credentials` cifrado = {cookie → valor}, `status`,
  `last_error`, `last_ok_at`; tela `/locais/:id/integracoes`, "Atualizar
  lista de Echo" só lê). Importação: `cat <cookies do alexa_media> | rake
  'alexa:importar[Casa]'` (Echo = família ECHO/KNIGHT/ROOK, com o ponto
  `speaker`; Fire TV e grupo de alto-falantes = FIRE_TV/WHA, só com a mídia:
  aviso continua só nas Echo). Os cookies são uma
  cópia: quando o HA renovar e a Amazon recusar (401/403), a integração fica
  "Com erro" e é só importar de novo. Canal `alexa:<id do ponto>` em
  `Notifier` (aviso, alerta, ação "Avisar"): manda `announce` pela fila
  (source automation). Nunca anuncie de teste.
- **Leitura periódica (F8)**: `Polling` no worker (`POLLING=off` desliga),
  só leitura: `devices.poll_s`/`integrations.poll_s` (segundos; padrão 1800,
  nulo ou 0 desliga; tela em minutos), `polled_at` = última tentativa. Um
  aparelho por vez com `GAP` (2 s) entre eles; Tuya com `listen` fica de fora.
  Driver com leitura = `poll(device)` + `unavailable!(device)` em
  `Polling::DEVICES` (tuya_local: conexão curta; xiaomi_miot); integração em
  `Polling::INTEGRATIONS` (Alexa: lista de Echo). "Atualizar agora" na página
  do dispositivo (operador+) → `PollDeviceJob`. Tuya: a conexão curta pode
  esbarrar no LocalTuya do HA (aparelho de conexão única); falhou = indisponível.
- **Valor empacotado e sensor de pulso (Lote 3)**: endereço do ponto com
  `decode` (`Points::Decode::DECODERS`), `field`, `match` (nil = ignora),
  `hold_s` (volta a falso, `PointHoldJob` com carimbo `reported_at`) e
  `push_only` (Tuya: só o dp empurrado conta). Vem do mapa de dados, nunca
  de código por aparelho.
- **Integrações (F8c)**: plugin por tipo em `app/services/integrations/`,
  registrado em `Integrations::PLUGINS`; nada de `case` por tipo fora dele
  (telas = partials `forms/_<key>` e `connect/_<key>`). Mapas de dp/propriedade
  → ponto em `config/device_maps/*.yml`. Varredura casa pelo `driver +
  external_id` (ou IP com `match: host`): nunca duplica, atualiza chave/IP,
  marca `removed_at`. Tuya (Lote 6): aparelho da conta é `tuya_cloud`
  (comando por `address.code`, `Drivers::TuyaCloud`), sub-dispositivo do hub
  adotável com `address.via`, tempo real pelo MQTT da conta
  (`Tuya::CloudListener`, `TUYA_CLOUD_LISTENER=off`), `match_drivers` casa
  com o `tuya_local` do mesmo device_id (não duplica; comando local, sem IP
  vai pela nuvem). O `tuya_cloud` com local_key (sem `via`) achado na rede
  (anúncio UDP ou sonda da 6668 pela `MDNS_SUBNET`/`APP_HOST`) **vira
  `tuya_local`** com host, versão e ouvinte, mesmos pontos (`Tuya::GoLocal`,
  `Tuya::Probe`, `GoLocalJob`; adoção, varredura, anúncio, reparo e o botão
  "Usar a rede local"; ajustes `auto_local`/`listen_on_local` em
  `tenants.settings["tuya"]`; selo `connection_mode`; `docs/integracoes.md`). Estado depois da varredura/adoção pelo `Plugin.refresh`.
  Ponto `event` dispara a cada aviso (clique repetido). Login QR próprio: não
  derruba o HA. Nunca comande de teste fechadura, sirene ou AR pela nuvem.
  Ar IR (`infrared_ac`, issues#402 e #414): pontos do bloco `ir_acs` do `tuya.yml`
  (`address.ir_ac` = campo, `ir_hub`, `ir_remote`). **Caminho principal = local**
  (issues#414, `IrClimate`): conjunto da biblioteca aberta (`config/ir_codes/`,
  JSON de climate do SmartIR, MIT; índice e mapa como dado; somar marca por PR)
  e transporte (ponto `remote` com `send_code` + `IR_FORMAT` no driver) no
  endereço do **aparelho** (`ir_codes`, `ir_transport`; a varredura não mexe);
  `Drivers.for` devolve o `IrClimate::Driver`, o código passa pelo
  `IrCodes::Convert` (Broadlink ↔ pulsos µs ↔ Tuya 16 bits LE), estado = último
  comando (só o Ligado liga/desliga; desligado, mudar ajuste só grava;
  combinação inexistente = a mais próxima) e a qualidade segue o hub
  (`IrClimate.follow!`). Com conjunto nunca vai pela nuvem, o `IrAc.refresh` e a
  Saúde `ir_ac_credential` pulam o ar. Web na página do aparelho, API
  `/api/v1/devices/:id/ir_climate`. Modelo fora da biblioteca (issues#415,
  `IrClimate::Learn`): assistente `/dispositivos/:id/ar-ir/aprender` (técnico+;
  no app pelo AppScreen) aprende um código por vez, Desligar primeiro, pela fila
  (`learn` com nome `ar-ir:<aparelho>:<chave>`, que o `Remotes` entrega ao
  aparelho); códigos em `address.ir_learn.commands` no formato do SmartIR,
  `ir_codes` = `learned` com o Desligar, pontos só com o que tem código e
  combinação sem código = 422 `no_ir_code` (`docs/integracoes.md`). **Sem conjunto** (recurso): comando e leitura pela
  OpenAPI do projeto Tuya IoT (`Tuya::OpenApi`: Access ID/Secret/região nos
  `credentials` da integração Tuya, opcionais; `Tuya::IrAc`): o comando leva
  o estado inteiro e só o Ligado liga/desliga; a leitura é só GET (varredura,
  Sincronizar, conferência de 10 min). Sem projeto = indisponível + Saúde
  `ir_ac_credential`. Spec só com WebMock (docs/integracoes.md).
- **Helpers (F8e)**: helper = ponto (`points.helper` = tipo, configuração em
  `address`) do dispositivo virtual "Helpers" do local (`external_id:
  "helpers"`, fora da lista de dispositivos). Cada tipo é um plugin em
  `app/services/helper_types/`, registrado em `HelperTypes::PLUGINS`, com a
  partial `web/site_helpers/forms/_<key>`; nada de `case` por tipo fora dele.
  **Tipo novo** = classe (`describe`, `fields`, `assign` e o que mudar:
  `initial_value`, `commands`, `new_value(cmd)`, `execute`, `actions`,
  `value_text`, `sourced?`/`refresh!`) + linha em `PLUGINS` + partial + spec
  (`docs/helpers.md`). `Points::Command` pergunta ao plugin
  (`commands_for`, `new_value`), o driver virtual entrega o `execute`, e
  `Automations.on_change` chama `HelperTypes.on_change` (refaz grupo, sensor
  calculado e estatística pelas `address.sources`). Temporizador termina por
  `HelperTimerJob` com carimbo (sobrevive a reinício). `restore: false`
  volta ao inicial no início do worker (`HelperTypes.boot!`). Telas e
  widgets desenham pela capacidade/comandos (`commands_for`/`actions_for`),
  nunca pelo tipo de helper.
- **Aplicativos (F8g)**: o Rails NUNCA monta o socket do Docker; só o
  serviço `supervisor` (`supervisor/server.rb`, imagem do app, `:8099` só na
  rede interna, `SUPERVISOR_TOKEN`). Catálogo = manifestos em
  `config/apps/*.yml` lidos por `lib/app_catalog.rb` (Ruby puro, usado pelos
  dois lados): imagem/portas/volumes/rede/devices só do manifesto, do pedido só
  as opções do schema. App novo = um YAML + spec do catálogo verde, nada de
  código (`docs/aplicativos.md`). Containers `ma-app-<chave>` com o label
  `minha-automacao.app`; o supervisor só mexe neles e, nos apps do sistema
  (Mosquitto, go2rtc), só status/log/reiniciar. Web só para o Dono, ação vira
  `AuditEvent` `app.<ação>`. "Abrir interface" redireciona para a porta do app
  na rede de casa (sem proxy: websocket). Sem `SUPERVISOR_URL` (VPS) só o
  catálogo. **Troca de segredo do servidor** (issues#160): `POST /system/secrets/rotate {names: [NOME]}` roda o
  `bin/ma-rotate` à parte (rótulo do atualizador, um por vez, 409), só para as marcadas `auto` no
  `server_env.list`; o valor nasce no script (chave de serviço: o Rails manda em `value`, só no Env); resultado em
  `backups/secrets-status.json`, aplicado uma vez pelo `SecretRotationSyncJob`; `recreate-apps NOME` (CLI do
  server.rb) recria os apps com `server_env`. **Apps (11/2026, aberto/fechado)**: manifesto com `command`,
  `cap_add` (só `AppCatalog::CAPS`), `sysctls` (só `SYSCTLS`), `ram_mb`
  (>= 1 GB = "Pesado") e `connect` (`integration:` plugin ou `ai:` provedor,
  `{host}` = IP do servidor; o "Conectar" libera o IP no `http_allow`); porta
  baixa só em `LOW_PORTS` (53); app de terceiro não usa nenhum desses.
  Provedor que prepara algo ao conectar = `self.prepare(account)`
  (`AiPrepareJob`). Descobridor MQTT novo = módulo em
  `Mqtt::Listener::DISCOVERY` (`DoubleTake`, `Espresense`). InfluxDB exporta
  em lote pelo `tick`, fora do `StateReport`. Dozzle fica de fora (socket).
- **Saída HTTP (F9)**: todo pedido para endereço digitado pelo usuário passa
  por `SafeHttp` (IP interno bloqueado, conexão presa ao IP checado, redirect
  rechecado). Liberação por instalação em `tenants.settings["http_allow"]`
  (Configurações → Sistema). Nunca use `Net::HTTP` direto com URL do usuário.
- **Ação `http` (F9)**: campo `:secret` cifrado na DSL (`{"enc" => …}`),
  `{{ secret }}` só na montagem dos textos; trace mostra só o host.
- **Energia (F9; por aparelho 11/2026, aberto/fechado)**: widget `energy` (`Dashboards::Energy`,
  rollups de hora + valor atual) e a tela `/energia` (`EnergyUse`: custo por aparelho pela tarifa
  do local, comparação, média aprendida por hora), sem tabela: tarifa e regra do aviso em
  `sites.settings["energy"]`; aviso fora do normal pelo `EnergyWatchJob` (:15) num `Notifier`
  agrupado por tag. Regra nova = chave em `watch`. `docs/energia.md`.
- **Agenda (F9)**: plugin `calendar` (`Integrations::CalendarPlugin`,
  `Calendars`): ponto `calendar` por agenda com `address.events`; o relógio
  das integrações é `Integrations.tick` (plugin com `tick(now)`), chamado pelo
  RunSchedulesJob antes dos gatilhos. OAuth de plugin: `oauth_callback` +
  `/integracoes/oauth/retorno` (state assinado). Modo Google só com
  `GOOGLE_CLIENT_ID` e `GOOGLE_CLIENT_SECRET`.
- **Entrar com Google** (`GoogleLogin`, `User.from_google!`): web pelo botão
  GIS (controller `google-signin`, `POST /entrar/google`), app por
  `GET /api/v1/auth/providers` + `POST /api/v1/auth/google`; aud = clients
  configurados, e-mail verificado, convite e duas etapas respeitados;
  vincular em Segurança. Clients e ENVs: `docs/login-google.md`.
- **Ponte Matter (expor, issues#117)**: ligar/desligar na aba Matter (`Bridges::MatterService`, botão só
  do Dono, `AuditEvent` `matter_bridge.on/off`) → supervisor `GET/POST/DELETE /system/matter-bridge`
  (container `minha-automacao-matter-bridge`, label `minha-automacao.matter-bridge`, rede do host, volume
  `<projeto>_matter-bridge-data` do perfil manual, teto de 192 MB, imagem do GHCR na `RELEASE_TAG` ou a
  `:local`). A chave (`ServiceApiKey` read+command, todos os locais; local novo entra pelo
  `Site#after_create_commit`) só vai no Env do container: nunca em tela, flash, auditoria ou log;
  desligar revoga. O serviço do compose (perfil `matter-bridge`) virou o "modo avançado" e, de pé,
  aparece como "ligada à mão" (409). Passcode/discriminator sorteados uma vez em `/data/pairing.json`
  (nunca 20202021). Ponte nova que o MA sobe = `runner` no plugin (`Bridges::Base`). Quem aceita cada
  tipo = `ecosystems` no `TYPES`. Saúde: `Health::Checks::Bridges` (só ponte ligada ou com exposição).
  QR para o app = elemento com `data-qr` (bloco `qr` do `AppScreen`). `docs/integracoes.md`.
  Grupos da Alexa (issues#305): áreas → grupos pela sessão da conta (`Alexa::GroupsSync`, prévia antes,
  vínculo em `integration.settings["groups"]`, nunca apaga nem tira o que não é do MA, automática desligada
  por padrão); `docs/integracoes.md`, "Grupos da Alexa".
  Nome na Alexa (issues#306): mudar o nome publicado (`BridgeExposure#label`) renomeia o aparelho casado
  pela sessão da conta (`Alexa::BridgeRename` → `AlexaBridgeRenameJob`, só pela mudança, nunca periódico;
  situação em `bridge_exposures.alexa_name`); `docs/integracoes.md`, "Validado com Echo", item "Nome".
- **Alexa Smart Home (F9)**: o vínculo é um `ApiToken` com `client: "alexa"` e
  `site_id`; o código de autorização é o próprio registro antes do primeiro
  uso (5 min; a rotação o consome). `ApiToken.find_by_access` só aceita
  `client: nil` (app) e `find_alexa` só o da Alexa. Cliente OAuth da
  instalação em `tenants.settings["alexa"]` (segredo só em digest). Interface
  nova = classe em `Alexa::SmartHome::Interfaces::PLUGINS` (`applies?`,
  `capability`, `properties`, `handle`). Exposição: `points/scenes.alexa_exposed`
  (padrão falso) e `alexa_name`; crítico só com `alexa_risk_confirmed`. No servidor da casa
  nada fica exposto: teste com token temporário e revogue.
- **Lote 4 (aberto/fechado)**: widget novo = classe em
  `Dashboards::Widgets::PLUGINS` (`describe type:, label:, required:, params:,
  bind:`, `errors`, `data`, `attrs`, `form`) + partial; o `case` do Resolver e
  do controller do painel ficou só com os tipos da F5 e cai no plugin no
  `else`. Provedor de clima = classe em `Weather::PROVIDERS` (formato comum em
  `weather.rb`). Filtro de consulta = linha em `Points::Query::FILTERS`
  (lambda); a mesma consulta serve ao painel, ao Liquid (filtro
  `points_where`, registrado só no render do `Automations::Context`) e ao
  dentaku (`Expr::AGGREGATES`, funções por calculadora com o contexto).
  Sensor calculado com consulta tem `sources` `["*"]` (refeito pelo `HelperStarRefreshJob` com debounce, nunca síncrono). Evento: plugin de
  gatilho responde `listens?(nome)`; `Triggers.event(site, nome, dados,
  cause:)` sempre põe `event` e `data` no payload; a ação `fire_event` não usa
  nome reservado (`Triggers::SYSTEM_EVENTS` e os `event` dos plugins). Medida
  do Sistema = entrada em `SystemPlugin::METRICS`. Importar do HA: cada
  entidade fixa vira entrada de ponto do blueprint (nada de mapear entity_id
  por nome).
- **Painel por dado (aberto/fechado)**: "o que existe" é só `Points::Query.exists?`;
  item de cartão = dado (`Dashboards::Facts`: `facts` no widget ou o padrão do local em
  `sites.settings["dashboard_defaults"]`, Configurações → Painéis → Padrões); estilo =
  `style_if` (`Dashboards::Style`, avaliado no `Resolver#decorate`); topo = `hero` da visão
  (`Dashboards::Hero`, `hero_now`); lista de um número = `drill` no plugin do widget
  (`/paineis/:id/w/:wid/pontos`); "dado velho" = `Dashboards::Staleness`. Nada disso tem
  `case` por tipo; ver `docs/dashboards.md` ("Painel por dado").
- **Arrumação como dado (aberto/fechado)**: colunas, selos e ícones das visões de cômodo e
  luz/técnico/segurança/potência do painel automático são consultas (`Dashboards::Arrange`:
  `arrange` no painel ou no local, `auto_rules` no local; Configurações → Painéis → Regras de
  arrumação); visão com `auto` se refaz a cada leitura até congelar (`Dashboards::AutoViews`);
  montagem por frase só pela IA da instalação, no rascunho (`Dashboards::Compose`); assistente
  = `Dashboards::Wizard`. Ver `docs/dashboards.md` ("Arrumação como dado").
- **Agilidade do editor (aberto/fechado)**: tudo vai para o **rascunho** por
  `Dashboard#save_draft!` (pilha de desfazer `dashboard_draft_steps`,
  `Dashboards::History`; publicar zera) e publicar passa pela revisão
  (`/paineis/:id/revisar`: prévia em iframes `?embed=1` + avisos do
  `Dashboards::Lint`, que não bloqueiam e olham pela chave do JSON). JSON Schema =
  `Dashboards::JsonSchema` do registro (prop própria do plugin em `schema_props`);
  "Adicionar ao painel" = linha em `Dashboards::AddTo::SOURCES`; ação de painel
  no Ctrl+K = `Search::DashboardActionsSource`; **busca global (aberto/fechado,
  `docs/busca.md`)**: fonte nova = classe `< Search::Source` (`call`, `prefix`, `lookup`) +
  nome em `Search::SOURCES`; tolerância e nota no `Search::Match` (Ruby, sem pg_trgm),
  recentes/favoritos em `Search::Recent`, item de Configurações = linha em `SettingsNav`
  (menu e busca); app pela `GET /api/v1/search` (`target`/`action`), web por `/busca/abrir`; área de transferência em
  `users.dashboard_prefs["clipboard"]`. Ver `docs/dashboards.md` ("Agilidade do editor").
- **Painel do dia a dia (aberto/fechado, ideias 9–13 e 23)**: condição nova do `visible_if`/`style_if`/
  `order_if`/`open_if` = classe em `Dashboards::Context::CONDITIONS` (sol e presença hoje); ação em lote =
  ação `command_query` do `Dashboards::Actions` (`Dashboards::Batch`: consulta só da definição publicada,
  papel x risco por ponto, crítico nunca); botões rápidos = `quick_actions` (ou o padrão do local por tipo);
  busca e favoritos pós-cache em `Dashboards::Personal`; painel por aparelho = `PanelDevice` (cookie
  `ma_device` / cabeçalho `X-MA-Device`); rodízio no quiosque = `PanelDevice#rotation` (passos, efeito, pausa),
  filtrado pelo `Dashboards::Rotation`, web por `?rodizio=<n>` + `Ss::SwapComponent`, app por
  `GET /api/v1/panel_devices/current`; efeito novo = entrada no registro do componentes-ui, nunca `case` (issues#409);
  salto = `PanelDevice#jumps` ("Pontos que chamam um painel" em Aparelhos), decidido pelo servidor no `Automations.on_change`
  (`PanelJumps`, só valor fresco), avisado por `panel_jump` no stream `[aparelho, :jump]` (web `turbo_stream_from` no
  quiosque, app `jump_stream` do `panel_devices/current`), vale o último e volta sozinho depois dos segundos (issues#411); link de convidado = `GuestLink` (`viewer`/`guest`, só widgets com
  `guest: true`, nunca crítico, auditado); "Saúde da casa" = `Presets::HealthPreset`. Ver
  `docs/dashboards.md` ("Painel do dia a dia").
- **Beleza dos painéis (aberto/fechado, `docs/dashboards.md` "Beleza")**: noite do tema pelo sol
  ou janela (`Themes.night?`, sem hora fixa), fundo por hora = faixas `backgrounds` no `theme`
  (dado), visão `plan` = classe em `ViewTypes::PLUGINS`, visão inicial = `start_view`, aceno de
  estado = `ss-cue`/`SsCue` da gem (nada de animação própria), widget só da web = `web_only?` no
  plugin (o app mostra "abrir na web"), álbum do quiosque = anexos do painel com `metadata.album`.
- **Modelos de card e painéis prontos como dado (aberto/fechado)**: card novo = modelo (tabela
  `card_templates`, item de pacote `card_template` ou `config/card_templates/*.yml`; widget `template`,
  `Dashboards::CardTemplates`), desenho só de `CardTemplates::LAYOUTS` (partial em `template_layouts/` + app,
  depois do componentes-ui), toque só por `Dashboards::Actions`; painel pronto = item `preset` de pacote ou
  manifesto em `config/dashboard_library/` (`Presets::DataPreset`, `{{ fields.x }}`); estilo de card = YAML
  em `config/card_styles/` (só tokens de `CardStyles::TOKENS`); exportar = `Dashboards::Export` (ids viram
  entradas); a casa inteira como kit = `Packages::KitExport` (issues#162: ids viram papéis e marcadores
  `items`, segredo/rede saem em `fill`; `docs/pacotes.md` "Exportar como kit"). Ver `docs/dashboards.md` ("Modelos de card...").
- **Lote 5 (aberto/fechado)**: serviço do HA novo no importador = linha em
  `HaImport::SERVICES` (método) ou `HELPER_COMMANDS`; o `case` do
  `HaImport#trigger`/`#condition` traduz a sintaxe do YAML do HA, não tipos
  daqui. Tradução de Jinja só no `Blueprints::Jinja` (o que não cobre devolve
  nil e o importador anota). Entrada de blueprint que escolhe registro do
  local = linha em `Blueprint::RECORD_INPUTS`. Voz: capacidade `stt`/`tts`
  em `Ai::CAPABILITIES`, provedor implementa `transcribe`/`speak` e declara
  `stt_model`/`tts_model`/`tts_voice`; `AiAccount.pick(capability:)` separa
  texto de voz. Fala gerada = anexo com URL assinada de 1 dia
  (`Ai::Audio.store`, apagada pelo `ActiveStorage::PurgeJob`). Evento
  `system_started` pelo `SolidQueue.on_start` (supervisor, uma vez por
  início). Sensor calculado "a cada" não depende das origens (`sources` vazio)
  e se refaz no `HelperTypes.tick` (RunSchedulesJob).
- **Lote 7 (aberto/fechado)**: integração do HA → daqui é dado
  (`HaImport::HA_PLUGINS` para recarregar e `integration_ok`, `HA_DRIVERS`
  para a consulta `integration=`); serviço que só anota no diário =
  `HaImport::LOG_SERVICES`. Os `case` novos do `Blueprints::Jinja` olham a
  árvore do Jinja e os estados do HA (on/off/unavailable), não tipos daqui.
  Variável do Liquid em volta (`assign`, item do `for`) chega ao `| calc`
  (`Context#calc(expr, locals)`); na expressão, `ponto.changed_at` são os
  segundos da última mudança e `defined('x')`, `to_timestamp(x)` e
  `integration_ok('tipo')` são funções da calculadora (`Automations::Expr`).
  Comando com valor `{{ }}` é texto Liquid resolvido na execução
  (`Dsl.template?`). `shell_command` do HA não tem equivalente de propósito
  (rodar comando no servidor de uma instalação multi-cliente não é seguro).
- **Lote 8 (aberto/fechado)**: formato de cor = linha em
  `Points::Color::FORMATS` ([codificar, decodificar]); o mapa de dados diz o
  formato, o `via` (driver) e os endereços irmãos (temperatura, modo). Driver
  grava `Point#raw_writes(valor, via)` quando não é um dp só (nil = `to_raw`).
  Evento deduzido do robô = linha em `vacuum_events` do `miot.yml`. Atributo
  de ponto muda só por `Point#report_attrs!` (dispara o gatilho `state` com
  `attribute`; o valor do gatilho não é convertido). Ponto novo do mapa entra
  no aparelho já cadastrado pela varredura (`Integrations.add_points`).
- **Lote 9 (aberto/fechado)**: vídeo de nuvem = `stream_url(point)` no
  plugin da integração + ponto `stream` com `address.on_demand` (Tuya:
  categoria em `streams` no `tuya.yml`). Atributos de Echo vêm do histórico
  de voz só quando uma automação ligada escuta (`Alexa::LastCalled.listened?`).
  Comandar por consulta e resumo do histórico são plugins de ação; o `case`
  do `PointsHistoryAction#row` escolhe a opção da própria ação (op), não tipo
  daqui. Importador: item publicado e solto do blueprint não é refeito.
- **Pacote 1 (aparelhos, aberto/fechado)**: aparelho da rede = plugin
  `< Integrations::LanPlugin` (uma integração por aparelho: `port`,
  `secrets`, `mdns`, `probe` → entrada) + driver em `Drivers::REGISTRY`
  (+ `Polling::DEVICES` se lê); `Device` aceita qualquer driver registrado.
  Mídia e controle remoto são capacidades (`media`, `remote`), não marcas:
  o aparelho diz o que faz em `address.supports` (corta
  `commands_for`) e o widget sai da capacidade (`Widgets.for_capability`,
  `describe auto:`), no painel automático e na página do ponto. Transporte de
  controle remoto = driver com `send_code`/`learn` chamando `Remotes.execute`
  (códigos em `address.codes`). Descoberta (`Mdns.browse`) só lista; na rede
  bridge do Docker o multicast não sai: `MDNS_SUBNET` liga a pergunta unicast
  por IP. Protobuf em `Proto`, WebSocket em `WsClient`. Detalhes em
  `docs/integracoes.md` (Pacote 1).
- **Pacote 3 (plataforma, aberto/fechado)**: pessoa, zona e painel de alarme
  são **helpers** (`person`, `zone`, `alarm_panel`); rastreador de presença =
  classe em `People::TRACKERS`, sonda de rede em `NetworkTrackerPlugin::PROBES`,
  modo de alarme em `AlarmPanel::MODES`, intenção de voz em `Assist::INTENTS`,
  fonte e tipo de item de pacote em `Packages::SOURCES`/`ITEMS`, mapa somável
  em `DeviceMaps::MERGEABLE` (Tuya/MIoT leem por `DeviceMaps.apply`). Código
  do alarme só em bcrypt e fora da tabela de comandos (`Points::Command#value=`
  no `new_value`; API mostra `public_address`). Coordenada exata só nos
  atributos do "Presença" do celular, apagada pelo `MobileAppPlugin.tick`
  (`location_keep_h`). Voz e Ferramentas comandam por `Shadow.for_site` e a
  voz nunca comanda ponto/cena crítica. Pacote nunca executa nada.
  **Kits** (issues#129): manifesto com papéis (`fields`, `Packages::Kit`) e
  itens `automation`/`scene`/`alert_rule`; o de-para (sugestão por nome, sem
  IA) fica em `packages.field_values` e volta na atualização; instalar não
  aciona nada (automação desligada, crítica só no rascunho, cena só gravada).
  Kits 2a (issues#150): item `script` e `{{ items.<tipo>.<key> }}` entre itens
  (`Packages::Refs`): ordem topológica, item com `items` validado na transação
  com os ids reais, poda em cascata com `reason` no plano.
  Ferramentas: só `user.admin?`. Tela `/pessoas` (morador+): fontes com confiança
  (`describe confidence:` no rastreador), tolerância para sair (`away_delay_s`, `Person.tick`),
  cômodo (`attrs.room`), dia pelas leituras e o assistente do celular (`People::Setup`);
  condição `person`. Docs: `presenca.md`, `alarme.md`,
  `assistente.md`, `pacotes.md`, `ferramentas.md`.
- **Sombra (F10)**: `Shadow.active?` = marca da automação/cena, `sites.shadow`
  ou `tenants.settings["shadow"]`; a execução guarda `automation_runs.shadow`
  (herda de quem causou e da thread). Ação nova = **segurada** por padrão:
  só declare `shadow_safe?` se ela não sai para fora (aparelho, aviso, rede,
  IA paga); a segurada roda pelo caminho da simulação (`dry_run?`) e vira
  `ShadowAction` (`shadow_effects` = pontos e comandos). Rede de segurança:
  `Shadow.intercept!` no `Points::Command.call` e `Shadow.block!` no
  `Notifier`, `SafeHttp` e `Ai::Request`; comando em helper que não comanda
  ponto (`drives_points?` falso) e em ponto de script roda e fica registrado
  (`executed`). Saída nova para fora = chamar `Shadow.block!` nela + spec no
  `f10_shadow_spec` (o teste percorre todas as ações registradas). Fonte de
  referência do comparador = plugin de integração com `reference` e
  `state_for`; de-para em `ExternalRef` (`source` = chave do plugin).
- **App (F7)**: o app só desenha o que o servidor resolve; regra de
  negócio (papel x risco, `can_command`, texto do valor) fica aqui. O
  `/cable` aceita `?access_token=` (só token do app, `ApiToken.find_by_access`)
  e o cliente manda `Origin` = endereço do servidor. Push FCM para Android é
  só de dados (`Push::Fcm`): mudou o formato, mudou o `Notices.show` do app.
  Aparelho do celular é da pessoa (`address.user_id`): só ela manda leitura
  ou remove. Sensor novo = linha em `MobileAppPlugin::SENSORS`.
- **Pacote 2 (helpers de medição)**: medidor por ciclo, integral, derivada,
  limite e tendência são plugins de `HelperTypes` (mediana entrou no Grupo e
  na Estatística). Estado interno do cálculo em `address.state`
  (`Plugin.state`/`save_state!`, sem disparar nada); o visível em `attrs`.
  Tipo com relógio = `clocked?` + `tick(point, now)` (o `HelperTypes.tick`
  chama). Ciclo do medidor = cron do `Fugit` no fuso do local. Ponto que só
  muda de qualidade também refaz os helpers dependentes (`docs/helpers.md`).
- **Pacote 4 (mensageiros)**: canal `messenger:<integração>`
  (`Notifier::Channels::Messenger`) para todo plugin de integração com
  `send_message`; Telegram, WhatsApp (Cloud API) e gateway HTTP são só
  plugins. Respostas de botão por `webhook(integração, request)` em
  `/mensageiros/:id` (o plugin valida) ou pela leitura do Telegram no worker
  (`TELEGRAM_LISTENER=off`). Nunca mande mensagem de verdade de teste
  (`docs/push.md`).
- **Minha Eva (issues#322, `docs/push.md` "Minha Eva")**: mensageiro `Integrations::EvaPlugin`. Liga por código
  (`POST {MINHA_EVA_URL}/api/v1/instalacoes`, URL padrão `https://eva.minhasuite.com`, `MINHA_EVA_URL` no
  `server_env.list`); chave e conta cifradas nas `credentials`, o código não fica. `send_message` só enfileira o
  `EvaEventJob(integração, aviso)`, que manda `POST /api/v1/eventos` (`X-Api-Key`; corpo `chave` `ma:<id do aviso>`,
  `assunto` = kind, `urgencia` alta para alerta/crítico, `titulo` ≤ 120, `texto` ≤ 500, `link` só com endereço público
  `*.minhasuite.com`, `conta`; sem imagem nem botões). Rede/429/5xx repetem (Transient::WAITS); 401/403 = erro de
  credencial, sem repetir. **Título e texto nunca vão para argumento de job, log, meulog nem `last_error`.** Ligar e
  desligar só dono/administrador: `manage_action :admin` no plugin (o `IntegrationsController` pergunta ao plugin;
  os outros seguem `:manage`). Remover no MA não avisa a Eva.
  **Caixa da Eva (issues#328, `docs/push.md` "Caixa da Minha Eva")**: `EvaInbox` manda alerta aberto (`alerta:<id>`)
  e aviso com `pending_actions` não arquivado (`aviso:<id>`) por `POST /api/v1/caixa/itens` (`abrir`/`resolver`), só
  o que o dono do vínculo vê; gancho no model (Alert, Notification; `respond!`/`evaluate!` chamam à mão porque gravam
  com `update_all`); o `EvaInboxJob` recebe só ids e lê o estado na hora; retry ~24 h; reenvio ao ligar e diário
  (`EvaInboxSyncJob`, até 50). `SafeHttp.request` aceita `open_timeout:` (3 s aqui, leitura 5 s).
- **Corte (aberto/fechado)**: verificação de saúde = classe `< Health::Check`
  (`describe key:, label:, icon:`, `items(tenant)` → `Health::Item`) + nome em
  `Health::CHECKS` (tela Configurações → Saúde, só administradores; erro vira
  aviso diário pelo `HealthCheckJob`). Requisito da troca = linha em
  `Cutover::REQUIREMENTS` (`rake cutover:check`, `docs/cutover.md`). Cópia
  fora de casa (G20) = `Backups` (cifra no formato do `openssl enc`) + destino
  em `Backups::DESTINATIONS` (SSH e S3; `docs/backup.md`); sem
  `BACKUP_OFFSITE_URL`/`BACKUP_PASSPHRASE` fica desligada. Papel por local
  `viewer` (Leitor): só passa no controller que declara `viewer_allowed?`
  (painel, ponto, câmera; na API painéis, pontos, locais e o próprio
  celular); `User#reader?` esconde menu e Configurações. Dado sensível (IP,
  usuário, URL, token, MAC) só para técnico/dono: `Sensitive` (chave nova em
  `KEYS`), serializers com `params: { reveal: }` (padrão é ocultar) e
  `reveal_sensitive?` na tela. Echo: ponto novo = linha em
  `Alexa::State::POINTS`.
- **P3 personalização (aberto/fechado)**: problema da casa sem código =
  `CustomHealthCheck` (consulta + expressão + texto, entra pela verificação
  `custom` de `Health::CHECKS`); texto de aviso/alerta = Liquid pelo
  `MessageTemplate` (contexto do `Automations::Context`; prévia com
  `preview=1` no create/update do `AutomationController`); voz = frase → cena
  ou script (`AssistCustomIntent`, intenção `custom`) e resposta
  (`AssistCustomResponse`, lida pelo `Intent.text` com `Assist.with_site`).
  Intenção ou verificação nova do produto continua plugin. `docs/personalizacao.md`.
- **Voz offline (aberto/fechado, `docs/assistente.md` "Voz offline")**: motor `auto` de
  `Assist::Engines` (padrão) usa a voz da rede da casa (provedor `local: true` no `describe`) e só
  depois a nuvem, se `assist_pipelines.cloud` e `Internet.online?` (HEAD em `INTERNET_CHECK_URL`,
  60 s; `MA_OFFLINE=1` força); IA do "não entendi" só por `Assist.ai_provider` (agente `intents` =
  nunca). Tipo de aparelho falado = entrada em `Assist::Kinds::DEFAULT` (ou
  `sites.settings["assist_kinds"]`); intenção que só casa pela forma recusa em `accepts?`. Estado da
  voz/modo offline = `Assist::Status` (web `/assistente/estado`, API `assist/status`). Spec: o
  `spec/support/internet.rb` dá internet por padrão; o offline chama o probe com a WebMock.
- **Distribuição** (`docs/PROPOSTA-distribuicao.md`): master verde = beta
  `vX.Y.Z-beta.N` (pré-release criada pelo CI), estável = beta promovida pelo
  `promover-estavel.yml` só quando a central do integrador diz que está apta
  (issues#144: N dias, padrão 3, sem falha em todos os pilotos;
  `Integrator::Promotion`, `GET /api/v1/integrador/promocao` com
  `INTEGRATOR_PROMOTION_TOKEN`; `forcar` à mão passa por cima e fica na tag);
  "atualizar sozinho" por servidor em `storage/update-settings.json`
  (`Updates.settings`), e o canal também, salvo ligado a uma central: aí vale o
  do grupo da instalação (`Integrator.channel`, Piloto = beta, Cliente =
  estável, seletor travado na tela), `Updates::Auto` no `UpdateAutoJob`. Versão só por `Updates.newer?` (beta < estável do mesmo
  número; a beta não volta para a estável dela). Fonte nova de versões
  implementa `latest(channel)`.
- **Painéis do HA** (`docs/dashboards.md`, fim): `Dashboards::HaImport` traduz
  o Lovelace resolvido com a mesma disposição (card novo = entrada em `CARDS`,
  nada de `case` por card fora dele); `Integrations::HaDashboards` busca e
  publica. Painel do app à parte (`dashboards.app_default`,
  `Dashboard.default_for(app: true)`). Ícone `mdi:nome` em qualquer lugar.
  Entidade do HA sem aparelho (clima, speedtest, o servidor) = linha em
  `HaServiceEntities::SERVICES` (passo "Serviços" do importador; cria só a
  integração que não pede nada); ação MIoT do HA (`_a_<siid>_<aiid>`) vira
  de-para `command:<comando>` no ponto que tem a ação, e o painel faz o toque
  com esse comando; DP do Tuya do HA com outro nome = `TUYA_CODES`. Toda
  automação tem um ponto `onoff` no dispositivo virtual "Automações"
  (`AutomationPoints`, fora da lista; ligar exige publicada; roda na sombra).
  Sensor template em YAML vem do `configuration.yaml` enviado no assistente
  (`HaMigration.templates_from`; o com gatilho fica anotado). Energia do Tuya
  (`add_ele`) é acréscimo: o ponto soma o que o aparelho empurra
  (`accumulate` + `push_only`) e começa do total do HA. Card statistic do HA
  = stat com `aggregate: "change"` e `period`.
- **Paridade com o HA (roadmap de vendas, compat)**: Diário = fontes em
  `Logbook::SOURCES` (`describe` + `fetch(filtro)`; cadastro técnico+,
  entradas só dono; cena acionada vira evento `scene`, entrada na web/app
  vira AuditEvent `login`), Histórico de vários pontos pelo
  `Points::Overlay` (`docs/diario-historico.md`). Energia: helper `tariff`
  (tarifa branca; widget de energia com `tariff_point` nele cobra hora a
  hora pelo `price_at`), widgets `energy_flow`/`energy_breakdown`/
  `energy_compare` e predefinição de painel em `Dashboards::Presets`.
  Mapa: `Maps` (só morador para cima, `Maps::MIN_ROLE`), widget `map`,
  Leaflet 1.9.4 por importmap (só carrega com mapa na tela), trajeto no
  atributo `track` do "Presença" do app (some com a coordenada). Assistente
  "Migre do HA" (`Integrations::HaMigration`, `HaMigrationJob`) por cima
  do `HomeAssistantImport` (progresso por `STEPS`); spec só com HA falso.
- **Substituir aparelho (aberto/fechado, `docs/integracoes.md`)**: `Devices::Replace` passa os
  pontos antigos (mesmo id: tudo que aponta continua certo) para o aparelho novo com o endereço do
  ponto novo, apaga o duplicado, AuditEvent `device.replace` com o antes (desfazer). Equivalência de
  propriedade/sentido para a sugestão = linha em `config/device_replace.yml`; inverter = `address.invert`
  genérico (`Points::Decode.invert`, no `from_raw`/`to_raw` e no MQTT). Técnico+, web/API/app.
- **Saúde dos aparelhos (aberto/fechado, `docs/saude-aparelhos.md`)**: regra de diagnóstico = classe
  `< Diagnostics::Rule` (`describe key:, label:, description:, subject: :device|:point|:integration, severity:`,
  `applies?(sujeito, ctx)` [+ `finding`, `fixes`], textos pt/en/es na classe) + nome em `Diagnostics::RULES`;
  reparo = `< Diagnostics::Fix` (`kind` ação/link/formulário, `role`, `available?`, `call`/`url`) + nome em
  `Diagnostics::FIXES`, **nunca comanda aparelho** (lê de novo, varre, muda cadastro, apaga órfão com AuditEvent
  `device.orphan_delete`). Limiares = `config/device_diagnostics.yml` (o local muda por cima em
  `sites.settings["device_health"]`, junto dos silenciados; classe do sensor por dica em `class_hints`).
  "Sem área" pula aparelho de serviço: `roomless?` no plugin da integração (aberto/fechado). Motivo de reinício
  (issues#149) = `reboot_log(device, since:)` no plugin da integração (aberto/fechado; FRITZ!Box, UniFi, Sistema),
  lido só em job da fila slow e guardado no cache (`RebootLogs`), nunca em tabela. Tela `/saude-aparelhos` (técnico+, web e app pelo
  AppScreen), verificação `device_health` na Saúde e aviso semanal das regras com notify pelo `HealthCheckJob`.
  Canal sem nome (issues#121): nome de fábrica só por `Point::DEFAULT_CHANNEL_NAMES` (não o `generic_name?`),
  sugestão/gravação/nome técnico em `Points::ChannelName` (Saúde e adoção), reparo de formulário declara o campo (`Fix.field`).
- **Desempenho (aberto/fechado, `docs/desempenho.md`)**: pontos do local e painel
  resolvido em cache curto na memória (`Dashboards::Cache`, chave = carimbo do local
  pelo `xmin`; painel por papel+minuto, 60 s; desligado nos testes), com o nível comum
  `Rails.cache` para o pré-aquecido (`Dashboards::Prewarm`/`DashboardPrewarmJob`, debounce 5 s
  por local, painel padrão de cada pessoa/papel). Web e app (`?lazy=1`) resolvem só a visão
  aberta (`Resolver only_view:`; as outras `lazy: true`). No Resolver, irmãos por
  `device_points`, áreas por `area`, nada de consulta por widget (`bin/rails perf:painel`
  mede com `perf:seed_paineis`). Aviso de mudança
  só pelo `Points::Broadcast` (medição agrupada em 1,5 s por ponto, `address.notify_s`).
  Banda morta padrão por unidade = linha em `config/deadbands.yml`. Tela de câmera usa
  `Drivers::Go2rtc.frame` (nuvem/caída em segundo plano, `?w=`; o `snapshot` síncrono
  fica para IA/aviso). Tarefa lenta = `include SlowJob` (fila `slow`, semáforo
  `JOB_SLOW_THREADS`), nunca um segundo processo de worker. Tempo por tela/widget no
  `Perf` (Saúde → Desempenho).
- **Pôr do sol no lugar da hora fixa (issues#124)**: `Automations::SunSuggestion` é a regra única (editor, regras
  simples e Saúde `SunLights`, informativa): luz = `Assist::Kinds.match?(site, "light", p)` como está (não unificar
  os outros `light?`); deslocamento pelo pôr do sol **mais cedo do ano**, nunca o de hoje; só propõe (rascunho ou
  formulário da agenda), nunca publica. `docs/automacoes.md`.
- Nunca acione de teste portão, sirene, ar-condicionado, irrigação ou
  bomba/filtro da piscina; leitura de estado pode.
- **Entrar na TV** (minha-automacao-app#35, `docs/app.md` "Entrar na TV sem digitar"): `TvLogin` é tabela sem
  tenant (como `api_tokens`), com os dois códigos só em digest, e cai com a pessoa (FK cascade + `has_many
  dependent: :delete_all`), sem passar pelo `Accounts::WipeData`. Aprovar e trocar por token são uso único por UPDATE
  condicional (como o `ApiToken.claim_code!`). O GET de `/tv` (`Web::TvLoginsController`) nunca aprova: só mostra o
  nome da TV; quem decide é o POST.

## Servidor local (casa)

HP (`hdx-ma`: 4 núcleos, 7,6 GB, SSD 120 GB; Debian 13) em `192.168.68.199` por reserva
no Deco (`ssh -i ~/.ssh/id_ed25519 herlon@…`; sudo pede senha, `herlon` no grupo `docker`),
trocado com o Dell em 12/11/2026 (o Dell ficou desligado, com o restart dos containers
desligado, como volta; o hub Zigbee do escritório estava na USB dele). Em
`/opt/minha-automacao`: `docker-compose.yml` (= `docker-compose.local.yml`),
`.env` (chmod 600, segredos gerados lá; nunca no repo: inclui
`MQTT_PASSWORD`, `Z2M_FRONTEND_TOKEN` e `SUPERVISOR_TOKEN`), `backups/` (pg_dump diário, 7 dias).
Serviços: db, web, worker, mosquitto (1883 na rede local), go2rtc (só 8555
de mídia exposta), supervisor (aplicativos; socket do Docker, sem porta),
backup e cloudflared (perfil `tunnel`). Apps instalados (`ma-app-*`) ficam
fora do compose, na rede `minha-automacao-apps` ou na `bridge`. `bin/deploy-local [tag]` no WSL: usa a imagem local do
runner (ou puxa), `docker save | ssh docker load`, sobe e espera o `/up`. Web
em `http://192.168.68.199/` (HTTP na rede: `ASSUME_SSL`/`FORCE_SSL=false`).
Acesso externo (`casa-automacao.minhasuite.com`): container `tunel-casa` fora do
compose (`~/tunel-casa`, autossh reverso para o `ms-tunel-casa` da VPS); se a
porta ficar presa no lado da VPS (troca de IP), encerre a sessão `sshd: casa` antiga lá.
O serviço `cloudflared` (perfil `tunnel`) só liga com `CF_TUNNEL_TOKEN` no `.env`. sudo pede senha; use `docker run -v` para mexer fora
de `/opt/minha-automacao`. Acesso inicial do dono em `acesso-inicial.txt`.

## Web

- **Acessibilidade (leitor de tela)**: roteiro do TalkBack/NVDA/Orca, achados e como rodar as auditorias em
  `docs/acessibilidade.md`. Telas do cliente (entrar, Início, aparelho, ponto, Avisos) auditadas por
  `spec/requests/acessibilidade_spec.rb`; anúncio sem tirar o foco pelas regiões de `web/shared/_live` e o
  `a11y_live_controller` (comando em `/comando`, sino). Chave com estado tem o **nome** no rótulo (a ação no `title`).
- **Novidades e Aprenda** (issues#166, porte do meu-gestor): as novidades vêm do manifesto do site
  (`Portal::News`, `SITE = "automacao"` → `www.minhasuite.com/automacao/videos.json`, `PORTAL_URL` opcional; cache de
  30 min e 5 min na falha, timeouts de 2 s + 3 s; `MA_OFFLINE=1` não busca e a lista fica vazia). Filtro por
  `plataforma` (web/app) e `papeis` = `User::ROLES` comparados com `users.role` (sem Membership). O visto é da conta:
  `users.news_seen_on` (base; nula = dia em que a conta nasceu) e `users.news_seen_ids` (slugs). Web: o "?" da barra
  (`Ss::HelpMenuComponent`, `/aprenda` e `/novidades`) e o modal `Ss::NewsDialogComponent` depois de entrar
  (`NewsHelper`, `session[:news_after_login]`: senha, Google, segunda etapa, passkey e a volta pelo `ma_remember`; não
  em criar conta, convite, ponte do app nem primeira configuração; nunca no quiosque, no embed, no convidado nem nas
  telas lidas pelo app). API do app: `GET /portal` + `POST /portal/news_seen` e `GET /news` + `POST /news/seen`, só com
  token do app (chave de integração = 403).
- **Título que se decifra (24/12/2026, minhasuite/issues#398, parte 3 da #378; componentes-ui v1.113.0, a v1.103.0 trouxe o efeito e a
  v1.112.2 mede a camada de novo quando a fonte chega no meio):** o layout `auth` daqui é próprio (não usa o
  `Ss::AuthLayoutComponent`, que traria o efeito sozinho), então o texto de cada h1 das telas dele é
  `render(Ss::ScrambleTextComponent.new(text: t(...), mono: false, once: true))` dentro do h1 de sempre, com as mesmas
  classes: Entrar, Criar conta, Segunda etapa (`sessions/mfa`), Esqueci a senha, Convite e Convite inválido e a
  autorização OAuth (`oauth/new`). Se decifra uma vez ao abrir, na fonte e na cor do h1; o 422 (senha errada) mostra o
  título pronto (`once: true`); com Reduzir movimento aparece pronto e o leitor de tela lê só o texto final (`.ss-sr`).
  Tela nova no layout `auth` segue o mesmo molde (`spec/requests/titulo_decifra_spec.rb`).
- Controllers em `app/controllers/web/`, finos, chamando os mesmos serviços
  da API. Caminhos em português (`/entrar`, `/notificacoes`, `/configuracoes`).
- Lista Clara vem da gem `componentes_ui` (tag no `Gemfile`, hoje `v1.118.0`, minha-automacao-app#40: o `confirm:`/`confirm_title:` nos botões de resposta da central de avisos, ver "Botões de comando do aviso" abaixo; v1.117.0, minhasuite/issues#409: o `Ss::SwapComponent`/`SsSwap` do rodízio de painéis; v1.113.0, minhasuite/issues#398: o título que se decifra nas telas de entrada, ver abaixo; v1.112.1: os avisos empilhados da v1.83.0, minhasuite/issues#357, sem ajuste de API: o `AppScreen` lê `#ss-toasts .ss-toast` igual; o carrossel de cenas (`depth: true`, sem `select:`) não muda; v1.110.0: o arrastar com ações na central de avisos, minhasuite/issues#373; v1.105.0: o coração de curtir dos favoritos, `Ss::LikeButtonComponent` ↔ `SsLikeButton`, minhasuite/issues#371; v1.100.0: o balão de valor do slider, minhasuite/issues#370; v1.86.0: o número que gira com desfoque nos KPIs, nas estatísticas e no total do widget de energia, minhasuite/issues#377; v1.112.0: o botão-barra que cabe o texto do fim em `block: false` e o `confirm:` do `SsMorphButton`, minhasuite/issues#391; o app usa o pacote na `v1.119.0`, que inclui a `v1.118.0`).
- **Botões de comando do aviso (minha-automacao-app#40):** o botão com `point_id` + `command` só aparece para quem
  pode comandar o ponto (`Notification#action_allowed?`, a regra papel x risco do `run_command`), na API
  (`NotificationSerializer.for(records, current_user)`, pontos da página numa consulta por `Notification.action_points`),
  na central da web e na TV (`Push::Tv.payload` leva `actions` e `alert_id`). Responder um deles sem o papel levanta
  `SiteMembership::Forbidden` antes de gravar: 403 na API e no `/push/resposta`, alerta na web, nada gravado. Cada
  botão leva `confirm`/`confirm_title` pelo risco do ponto (`Notification#action_confirm`, a regra do `dw_confirm`).
  Contrato em `docs/push.md`; specs em `spec/requests/aviso_botao_comando_spec.rb`.
  **Botão-barra** (`Ss::MorphButtonComponent(variant: :bar, block: false)`, issues#391) em "Fazer backup" (Backups) e
  "Atualizar agora" (Sistema, um `ss_form_with` com o `tag` oculto e o `data-turbo-confirm`): o wrap do botão leva id
  fixo e `data-turbo-permanent` (o ✓/✗ fica os 1,6 s depois do morph), e o erro (`Backups::Error`/`Updates::Error`)
  volta com `flash.now[:alert]` e render da tela com 422, porque o ss-morph só dá ✗ com o `turbo:submit-end` sem
  sucesso (redirect conta como sucesso). O ícone do componente é o **nome** da gem (`icon: "download"`), não o SVG do
  `icon()`. O `AppScreen` manda o submit com `morph: "bar"`, `done` e `failed` (rótulo pelo `data-ss-morph-label-value`).
  **Avisos com arrastar:** `/notificacoes` usa `Ss::NotificationCenterComponent(swipe: true)`: no toque, arrastar o aviso
  para a esquerda mostra Lida (`read_swipe_only: true`, porque abrir já marca como lido e o mouse não tem o ✓),
  Silenciar (as horas num balão) e Arquivar (com o desfazer); nas Arquivadas, Desarquivar. Com o mouse nada muda.
  No app, `SsNotificationCenter(swipeActions: true)` na tela de Avisos.
  **Slider:** `Ss::RangeComponent(bubble: true)` só nos ranges de linha (controle de ponto `points/_control`, recurso
  `dashboards/features/_slider` e desfoque/escurecer do `_theme_form`): o balão com o mesmo texto do `<output>`
  (`dw_range_format`) segue o polegar e o `submit: :release` continua mandando um comando só, ao soltar
  (`spec/requests/balao_slider_spec.rb`). Os ranges `variant: :fill` (`widgets/_tile`, `features/_bar`) ficam sem:
  a gem não desenha o balão no fill e o valor já vem escrito na barra. No app o par é o `SsSlider` (`showBubble`, ligado
  por padrão). Lista Clara:
  tokens, `.ss-*`, `Ss::*Component` e os controllers `ss-*` (`controllers/index.js`
  carrega os da gem). **Componente primeiro**: tela nova ou mexida usa o
  `Ss::*Component` (exemplos na vitrine da gem, `rails/sample/app/views/vitrine/`);
  classe `.ss-*` solta só onde não há componente; peça genérica que falta nasce na
  gem (skill `lista-clara`), nunca aqui.
- Moldura: `Ss::AppShellComponent` no layout (`shell_nav` com separador antes de
  Configurações, selo 0 some; avisos no sino do topo, slot `bell` = `web/notifications/_bell`, não no menu, e as
  preferências deles na central `/notificacoes/preferencias`, não em Configurações; Locais e Saúde dos aparelhos
  dentro do `web/settings/_frame`; selo de painel = `Ss::BadgeComponent`; sem busca dentro do painel (Ctrl+K); `tenants:` só no Diário/Histórico/Mapa pela
  `web/shared/_site_switch`; `main_max: "80rem"` a não ser com `content_for :wide`) e
  `ss_app_shell_head` no `<head>` (menu recolhido no `<html>`, sobrevive ao morph).
  "Falar com a casa" é o `Ss::FabComponent` do layout (`web/assist/_fab`, fora do `<main>`, local pelo
  `assist_site`), em toda tela; o topo do painel é o `Ss::PageComponent(eyebrow:, compact: true)` com o
  editar só em ícone (sem herói em degradê, sem atalho "Painéis").
  Cabeçalho pelo `web/shared/_header` (`Ss::PageComponent` só com o topo; `view_transition:` = o registro cujo card
  da lista leva `ss_view_transition_attrs`: aparelhos, áreas e automações, v1.9); vazio pelo
  `Ss::EmptyStateComponent` (com a ilustração do produto: `web/shared/_empty_art`,
  `with_art`); tabelas pelo `Ss::DataTableComponent` com ordem no servidor
  (`TableSort`); paleta Ctrl+K `Ss::CommandPaletteComponent` (`web/shared/_palette`,
  grupos e subtítulos do `/busca`).
- `icon("nome")` (SVG de `app/assets/images/icons`, ou `mdi:nome`) vai direto nos
  `icon:` dos componentes; passe `icon("x", "")` para o componente dimensionar.
  Ícone novo = copiar o .svg e pôr o nome em `config/locales/icons.yml` (rótulo do
  `IconPickerComponent`). Sem emoji/unicode na tela.
- Confirmação: `Ss::ConfirmDialogComponent` global no layout; todo
  `data-turbo-confirm` abre ela. Ação que apaga/remove leva
  `turbo_confirm_tone: "danger"` e `turbo_confirm_button:` (o verbo); comando de
  ponto com risco vai pelo `confirm_title:` dos componentes (`SwitchComponent`,
  `DeviceTileComponent`) com o risco no título.
- Fuso: gráfico, faixas e diário recebem `time_zone:` com o fuso IANA do local
  (sem `Time.use_zone` na view).
- CSS: **nenhum CSS próprio** (desde 14/11/2026): o `application.css` só importa o Tailwind e o build da gem,
  e o `spec/componentes_ui/conformidade_spec.rb` (`ComponentesUi::Conformidade`, sem exceções) barra CSS, tag
  crua (`<button>`, `<input>`, `button_to`, `*_field_tag`, `form_with` sem `ss_`), cor literal/da paleta, card à
  mão e classe de estado no JS que não seja `ss-*`/`is-*`. Desenho de domínio (grade do painel = `.ss-span-grid`/
  `.ss-span` com `--ss-span-m/t/d`; planta = `FloorplanHelper`; editor, quiosque, robô, mapa, voz, primeira
  configuração e ilustrações) fica em utilitário do Tailwind com os tokens da gem; movimento pelas
  `.ss-anim-*` da gem (ou `animate-[ss-a-*]` quando precisa de duas); papel de parede no `<body>` = `.ss-wall`
  (`--ss-wall-*`, `.is-dim`, `.ss-wall-glass`); campos que dependem de um select = Stimulus `ss-reveal`
  (`data-ss-reveal-for`). Estado mudado por JS = classe `is-*` + variante `[&.is-x]:` no markup; posição/tamanho
  por variável (`style.setProperty("--x", …)`), nunca `el.style.left`. Classe sem CSS (`dw-ed-w`, `dw-fp-img`,
  `ma-kiosk-pop`) é só gancho de JS. **Nada de peça genérica aqui**: card `ss-card ss-card-pad` +
  `Ss::CardHeaderComponent`, frase `Ss::NoteComponent`, linhas `.ss-item`, ícone `.ss-icon-tile`, botão
  `Ss::ButtonComponent` (`variant: :bare` para conteúdo livre, `:item` em menu), seletor `Ss::SegmentedComponent`,
  tarefa `.ss-checklist [role=checkbox]`, temas `f.ss_swatch_radio`, chips `f.ss_chip_check_box`. Caixa de marcar
  solta = `ss-inputs` e base = `ss-base` no `<body>`. Menus `<details>` (`.ss-menu`, `.ma-kiosk-pop`): Esc/clique
  fora no `application.js`.
- Stimulus: comportamento genérico é da gem (`ss-copy`, `ss-filter`, `ss-poll`,
  `ss-reload`, `ss-autosubmit`, `ss-check-all`, `ss-sortable`, `ss-scroll-current` nas faixas de chips, `ss-theme` e
  `ss-privacy` no `<body>`). Os do produto (`controllers/`) são só de domínio:
  câmera/voz, mapa, planta, quiosque, editor de painel, primeira configuração,
  Google/passkey/push. Tema na chave `ss-theme` (o `web/shared/_theme_head` migra a
  antiga `theme` uma vez); "esconder valores" continua na chave `privacy`
  (`data-ss-privacy-key-value`). O `AppScreen` lê `ss-poll`/`ss-reload` como os
  blocos `poll`/`reload` do app.
- Densidade (v0.11): `ss_density_head` no `<head>` dos layouts (junto do
  `_theme_head`) e o `Ss::DensityPickerComponent` em Configurações → Aparência
  (`#densidade`). Como o claro/escuro, é **deste aparelho** (localStorage
  `ss-density`), não do perfil: o tablet da parede pode ser confortável e o
  computador compacto. CSS de tela não fixa altura de controle: usa os tokens
  `--ss-*` da gem (`--ss-control-h`, `--ss-gap`, `--ss-card-pad`…).
- Telas do app: o app lê esta mesma web pelo `AppScreen` (`docs/app.md`); ao mexer
  em markup, rode os `spec/requests/appweb*_spec.rb`.

## Armadilhas

- Comentário `<%# locals: (...) -%>` só pode ter a assinatura: texto depois
  dela vira código e quebra o template.
- ERB `<% case %>` + `<% when %>` em linhas separadas não compila; use if/elsif.
- Componente com bloco de chaves: `render(Ss::XComponent.new(...)) { ... }`. Sem os parênteses
  do `render`, o `{ }` vai para o `.new` e o conteúdo some (o `do … end` não tem esse problema).
- `ai_response("k" => v)` sem chaves vira keyword: passe `({ ... })`.
- Request spec com array de objetos precisa de `as: :json`.
- Spec nunca sai para a rede (WebMock): stub de tudo que é externo.
- Nunca nomeie método de controller `process` (é o despacho do Rails).
- `where.not(col: x)` descarta NULL.
- `normalizes` roda depois do cast: decimal com vírgula do formulário precisa
  de setter próprio.
- Modelo tenant-scoped sem empresa atual levanta `NoTenantSet`
  (`require_tenant`): em job, script e spec use `ActsAsTenant.with_tenant`.
- `pg_dump` do container de dev é o 18 (PGDG, `.devcontainer/Dockerfile`): o
  17 do Debian recusa o servidor 18 e o `db:migrate` não gera o structure.sql.
- `Reading`/`ReadingRollup` não têm chave primária: sempre `order(...)` antes
  de `first`, e grave com `insert_all!`/`upsert_all`.
- Partição `readings_default` com linhas do mês impede criar a partição
  daquele mês (o job roda antes do mês começar; se falhar, mova as linhas).

## Deploy

Push no `master` → quality → imagem `ghcr.io/minhasuite/minha-automacao` e
release beta (o "Atualizar" das instalações lê) → `deploy-demo`. A casa recebe
por `bin/deploy-local <tag>` (seção "Servidor local") ou pelo "Atualizar".
Boot com `db:prepare`.

**Demonstração (revisão da Play).** O job `deploy-demo` sobe a imagem `latest`
em `/opt/minha-automacao` na VPS com o `docker-compose.demo.yml`
(`minhasuite/.github/.github/actions/deploy-vps@master`: saúde no `/up` e volta
para a imagem anterior se quebrar; secrets `VPS_SSH_KEY`/`VPS_HOST`/`VPS_USER`).
O `.env`, a conta do revisor (`MINHA_AUTOMACAO_REVIEW_*`), os scripts da casa de
demonstração e a rota do Caddy ficam em `minha-infra`
(`platform/minha-automacao-demo/`, `vault/`, `caddy/sites/minhaautomacao.conf`).
Mudou o login ou o que o app precisa para entrar? Confira as instruções do
revisor no Play Console (Conteúdo do app › Acesso ao app).
