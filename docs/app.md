# App Flutter (F7)

O app `minha-automacao-app` (mesmo workspace, `com.minhasuite.minhaautomacao`)
é nativo, sem WebView, e **genérico**: tudo o que mostra vem do servidor. Ele
não conhece nenhuma casa, aparelho ou automação; desenha o painel resolvido
(`docs/dashboards.md`) e manda comandos pela mesma API da web.

## O que o servidor oferece ao app

| Para quê | Onde |
|---|---|
| Login, refresh, sessão | `POST /api/v1/auth/{login,refresh}`, `DELETE /auth/logout`, `GET /me` |
| Modo cliente (issues#126) | `GET /me` → `client_mode` (booleano, aditivo): `true` para quem não é técnico nem dono em nenhum local (`User#client_mode?`). O app só obedece: sem a aba Automações, sem editar painel, sem Configurar a casa e sem as ferramentas do menu (Diário, Histórico, Mapa, Pessoas, Energia, Detecções, Dispositivos, sensores e tags). Sem o campo (servidor antigo) = `false`. As rotas técnicas da API e da `/screen` dão 404 nesse modo (`ClientMode`) |
| Locais, áreas, aparelhos | `GET /sites` (com `my_role` e `points_stream`), `/sites/:id/areas`, `/sites/:id/devices` |
| Pontos de um aparelho como o app desenha | `GET /devices/:id/points?view=app` (texto, `commands`, `actions`, `can_command` pelo papel) |
| Painel | `GET /sites/:id/dashboards`, `GET /dashboards/:id` (resolvido, `points` com `can_command`) |
| Menu lateral do app (minha-automacao-app#23) | Cada painel do `GET /sites/:id/dashboards` (e do create/update/publish/revert) traz `sidebar` (booleano, "Mostrar no menu"). `GET /me` → `sidebar: {order: [...], hidden: [...]}` lido de `dashboard_prefs["sidebar"]` (a escolha de Aparência, na web; listas vazias sem escolha), com as chaves do menu da web: `home` = o painel padrão, `dash:<id>` = os outros. O app põe no topo do menu o padrão do celular (`default: true`) e os marcados, na ordem do `order` (sem chave, depois, na ordem do servidor) e sem os `hidden`; sem nenhum marcado, só o padrão. Sem os campos (servidor antigo): todos os painéis da lista. O app só lê; ordenar e esconder continua na web |
| Comando | `POST /points/:id/commands` (papel x risco no servidor; o app pede confirmação quando `risk` ≠ normal ou `confirm`) |
| Histórico | `GET /points/:id/history` |
| Câmera | `GET /points/:id/snapshot[?w=largura]` (JPEG pelo Rails; o go2rtc nunca fica exposto; `X-Frame-At`, `X-Camera-Offline`) |
| Cenas e automações | `GET /sites/:id/scenes`, `POST /scenes/:id/activate`, `GET /sites/:id/automations`, `PATCH /automations/:id {enabled}`, `POST /automations/:id/run` (`confirm_critical`) |
| Alertas e avisos | `GET /alerts`, `POST /alerts/:id/ack`, `GET /notifications` (com `actions`, `url`, `image_url`, `level`, `count`, `mute_key`; filtros `kind`/`area_id`/`level` e as opções em `meta.filters`), `POST /notifications/:id/respond {action_id}` (cada botão de `actions` com `confirm`/`confirm_title`, nulos sem confirmação; os de comando que a pessoa não pode tocar não vêm e responder um deles dá 403 `forbidden` sem gravar; 409 `already_responded` com o aviso relido em `error.details.notification`, `responded_by` = quem respondeu; minha-automacao-app#40), `POST /notifications/:id/mute {hours}`, `DELETE /notifications/mutes?key=`, `GET /notifications/digest`, `GET|PATCH /notifications/preferences` (`docs/push.md`, "Menos ruído") |
| Push | `POST/DELETE /device_tokens` (FCM no celular; `platform: "tv"` com o id de instalação na TV, que recebe pelo `TvChannel`) |
| Sensores do celular | `POST /sites/:id/mobile_devices`, `POST /mobile_devices/:id/sensors`, `DELETE /mobile_devices/:id` |
| Pontos do local (widgets, atalhos e controles do Android) | `GET /sites/:id/points?view=app[&commandable=1]`, `GET /points/:id?view=app` |
| Editor do painel no app (técnico/dono) | `GET /dashboards/:id/definition` (rascunho + `meta.catalog` dos plugins de widget), `PUT /dashboards/:id {definition, publish}` |
| Acesso técnico temporário (só o dono; issues#133) | `GET /support_accesses[?status=active&user_id=]`, `POST /support_accesses {user_id, site_ids: [], hours: 1\|4\|24\|72}` ou `{user_id, site_ids, expires_at}` (ISO 8601, futura e em até 30 dias), `DELETE /support_accesses/:id` (encerra na hora). Devolve `id`, `user` {id, name, email}, `sites` [{id, name}], `site_ids`, `expires_at`, `remaining_s`, `status` (active/revoked/expired), `granted_by`, `revoked_by`, `revoked_at`. Administrador e membro = 403; chave de integração não entra; erro de regra = 422 `validation_failed`. A tela do app é a da web (Configurações → Pessoas → pessoa, card "Acesso técnico") pelo `/api/v1/screen`; o campo de data própria chega com `kind` `datetime-local` |
| Aprenda e Novidades do portal (issues#166; só o token do app, chave de integração = 403) | `GET /portal?platform=app` → `learn_url`, `news_url` (nulo sem novidade publicada), `latest_news_on`, `unseen_news` (o selo da seção Ajuda do menu); `POST /portal/news_seen` (abriu Novidades: todas vistas). `GET /news?platform=app` → `items` (até 3 não vistas, `id`/`title`/`summary`/`date`/`video_url`/`thumbnail_url`/`page_url`), `more`, `total`, `all_url` (o modal ao abrir o app); `POST /news/seen {platform, ids}`. Fonte = o manifesto do site (`Portal::News`); site fora do ar ou `MA_OFFLINE=1` = lista vazia, nunca erro. Servidor antigo responde 404 e o app segue sem modal, com Aprenda no endereço fixo |
| Fila e jobs (só o dono; `docs/fila.md`) | `GET /api/v1/system/queue` (resumo do Solid Queue + latência dos comandos fila x aparelho, por driver) |
| Descoberta na rede de casa | mDNS `_minhaautomacao._tcp` (serviço `mdns` do compose local, `bin/mdns-announce`) |

## Tempo real

O mesmo Action Cable da web: `wss://<servidor>/cable?access_token=<access>`
com o cabeçalho `Origin` igual ao endereço do servidor
(`ApplicationCable::Connection#app_user`). O app assina o `PointsChannel` com
`signed_stream_name` = `Site#points_stream` e recebe
`<turbo-stream action="point_changed" target="<id>">`; se o ponto está nas
dependências do painel aberto, relê `GET /dashboards/:id`. O access vence em
30 min: a conexão aberta segue; a reconexão usa o token renovado.

**TV** (minha-automacao-app#30, `docs/push.md` "Avisos na tela da TV"): na mesma conexão a TV assina
`{"channel":"TvChannel","token":"<id de instalação>"}` e recebe `{type: "notification", notification_id, title,
body, image, tag, priority, display_s, action_token}` e `{type: "clear", tag, notification_id}` (lido em outro
aparelho). Ao conectar e reconectar, pede `GET /notifications?level=critical&unread=1` e mostra o crítico perdido.

## Push com botões (FCM)

`Push::Fcm` manda ao Android uma mensagem **só de dados** (`type:
notification`, `title`, `body`, `actions` em JSON, `token`, `image`, `tag`,
`priority`, `group`, `requireInteraction`, `notification_id`). O app monta a
notificação (canal `avisos` ou `criticos`) inclusive fechado, e o botão
responde em `POST /push/resposta {token, action_id}` sem sessão (o token é da
pessoa e do aviso, vale uma vez). `type: clear` apaga pela tag. iOS recebe a
notificação do sistema + os dados.

**Crítico insiste e o toque marca lido (issues#120)**: o aviso crítico
(`priority: critical`) leva o `token` **mesmo sem botões** (o contrato só
ganhou o campo: app antigo segue funcionando). Tocar no **corpo** do crítico
chama `POST /push/resposta {token, action_id: "ma-read"}` pelos mesmos
endereços (`roots`) dos botões e depois abre o `url`: o servidor só marca
`read_at` (não é resposta, não dispara "Resposta de aviso") e a repetição do
push (`Notifications::Repeat`, a cada `critical_repeat_s` até
`critical_repeat_max` vezes) para. Cada repetição chega com a mesma tag e o app
toca de novo (`onlyAlertOnce` só no progresso). **Não perturbe**: em Mais →
"Conta e configurações" a linha "Crítico fura o Não perturbe" mostra o
estado e abre a tela do sistema
(`ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS`) pelo `ma_phone`
(`MaPhone.dndAccess`/`openDndAccess`). Com o acesso concedido, o canal de
críticos é criado pelo `ma_phone` em Kotlin (`MaPhone.criticalChannel`, o
`flutter_local_notifications` não expõe `bypassDnd`) com o id novo
`criticos2` e `setBypassDnd(true)`, e o antigo `criticos` é apagado (o Android
não muda canal já criado); sem acesso, segue o `criticos`. iPhone e PWA não têm
canal: lá o crítico só fica até tocar.

**Ligado** (31/10/2026): projeto Google Cloud/Firebase `minha-automacao-114798`
(um projeto por app, convenção do `minha-infra`, skill `android-suite`), app
Android com os SHA-1/SHA-256 da chave de upload. O `google-services.json` fica
em `vault/android/minha-automacao-google-services.json`, em
`android/app/google-services.json` (gitignored) para o build local e no secret
`GOOGLE_SERVICES_JSON_BASE64` do CI. O servidor envia com a conta
`fcm-sender@minha-automacao-114798.iam.gserviceaccount.com` (só o papel
`roles/firebasecloudmessaging.admin`; chave em
`vault/firebase/minha-automacao-adminsdk.json`): no servidor da casa `FCM_CREDENTIALS_JSON`
e `FCM_PROJECT_ID` em `/opt/minha-automacao/.env`; na VPS
`MINHA_AUTOMACAO_FCM_CREDENTIALS_JSON`/`MINHA_AUTOMACAO_FCM_PROJECT_ID` no
`.env` de `/opt/minha-automacao` (o compose repassa ao web e ao worker). Valor
de uma linha, entre aspas simples, gravado por script Python (nunca `awk -v`).
Trocar a chave: nova chave da conta, regravar as duas `.env`, `docker compose
up -d web worker`. Sem credencial o app funciona inteiro, só sem push.

**Avaliar alertas (issues#128)**: aviso com "Pedir avaliação" traz no
`actions` do push e do `NotificationSerializer` os botões `ma-ia-ok`/
`ma-ia-falso` (primeiro) enquanto pendentes; o app não tem regra nova: o
`Notices.show` monta o que vem e o `Notices.respond` chama `POST
/push/resposta`. A API manda também `evaluation` (aditivo: nil sem avaliação
pedida; senão `{pending, result, label, user, at}`) e aceita
`evaluation=pending` no `GET /api/v1/notifications` e no `PATCH
/notifications/read`; `meta.filters.evaluations` só vem preenchido quando
algum aviso pede avaliação (o chip "A avaliar" da tela Avisos aparece por
ele). O resumo (`/notificacoes/resumo`, tela do servidor) leva a
`/notificacoes?evaluation=pending`: o app abre os Avisos nativos com o filtro.

**Tocar no push (issues#132)**: o payload da notificação local leva o `url` do `data` (e o título); o toque no
corpo, sem botão, abre a tela do servidor desse caminho (`ServerScreen`), com o app aberto ou abrindo por ele (o
`getNotificationAppLaunchDetails` guarda o toque até o app ter tela). Vale para qualquer push com `url` interno
(resumo diário, relatório mensal `/notificacoes/resumo-mensal?mes=AAAA-MM`). A tela Avisos tem os atalhos "Resumo
do dia" e "Relatório mensal".

O botão da notificação depende do receiver
`com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver` no
`AndroidManifest.xml`; sem ele o toque em Sim/Não não faz nada com o app em
segundo plano ou fechado.

## App do celular (G17)

Integração `mobile_app` (`Integrations::MobileAppPlugin`, no catálogo como
"App do celular"): cada celular com o app vira um aparelho **virtual** do
local, da pessoa que entrou (`external_id` = `mobile_app:<user>:<install_id>`,
`address.user_id`). Sensores = `SENSORS` (campo → ponto):

| Campo | Ponto | Capacidade |
|---|---|---|
| `battery` | Bateria (%) | `measure`, `device_class: battery` |
| `charging` | Carregando | `onoff` só leitura, `battery_charging` |
| `wifi` | Wi-Fi (SSID; vazio = fora do Wi-Fi) | `text` |
| `location` | Presença (`Em casa` / `Fora`) + atributos `latitude`, `longitude`, `accuracy`, `distance_m` | `enum` |

Presença: distância até o local (latitude/longitude do cadastro) menos a
imprecisão do GPS ≤ raio (`settings.home_radius_m` da integração, padrão
150 m, ajustável em Integrações → App do celular). Sem coordenadas no local,
não há ponto de presença. Sensor novo = entrada em `SENSORS` + o app mandar o
campo. O app manda as leituras ao abrir, ao voltar para ele e a cada 15 min
com ele aberto (leitura em segundo plano fica para a próxima rodada).

### O celular no Mapa (paineis-ia)

O celular só se registra quando a pessoa liga um sensor em **Mais → Sensores do celular** (nada vai
sem consentimento). A primeira localização (`MobileAppPlugin.report!` com `location`) liga o
"Presença" do celular à **pessoa** do dono do aparelho (`link_person!`: a pessoa com
`address.user_id` ganha a fonte; sem ela, cria pelo assistente da tela Pessoas,
`People::Setup.create_person!`, marcada `address.auto`), como o `person` do HA: ele aparece no Mapa e
em Pessoas sem passo a mais. Pessoa criada à mão para o mesmo usuário ou com uma fonte da automática
a substitui (`HelperTypes::Person.saved`; hook genérico `saved(point, fresh)` no `HelperTypes.save`). `Maps.data(site, user:)` traz `phone`
(`none` = o app nunca registrou este celular; `no_location` = registrou sem localização; nil = ok):
a web mostra o passo num `Ss::CalloutComponent` e o app, no Mapa, um `SsCallout` com o botão
"Ligar a localização agora" (consentimento → permissão do Android → primeira leitura → recarrega).

## Testar

- Servidor: `spec/requests/f7_app_spec.rb` (+ `points_channel_spec`,
  `lote1_spec` para o FCM).
- App: `flutter test` (smoke de todas as telas com respostas reais em
  `test/fixtures/api.json`, regravadas por `test/fixtures/capturar.rb`).
- Contra o servidor da casa: usuário de teste próprio (criar e apagar no fim); nunca a
  conta do dono, nunca comandar aparelho real além do combinado.

## Pacote 3 no app

- Sensores do celular: intervalo escolhido (5, 15, 30 ou 60 min com o app
  aberto) e economia de bateria (localização pela rede; nenhuma com bateria
  baixa fora da tomada). A resposta de `POST /mobile_devices/:id/sensors` traz
  `zone` (zona onde a localização caiu), nunca a coordenada; a tela mostra
  "Zona agora". Pessoas e zonas em `docs/presenca.md`.
- Widgets `people` e `alarm` (teclado; o código vai no comando e não fica no
  app). Painel de alarme em `docs/alarme.md`.
- Microfone no Início: grava (AAC) e manda para `POST /sites/:id/assist`
  (multipart `audio`, ou `text`), mostra o que entendeu e a resposta e toca a
  fala (`audio_url`). Ver `docs/assistente.md`.

## App 0.2 (app2)

- Primeiro uso: o login procura `_minhaautomacao._tcp` na rede (mDNS) e
  oferece o servidor achado; o anúncio é o serviço `mdns` do
  `docker-compose.local.yml` (rede do host, só UDP 5353). Biometria opcional.
- Android: widget de ponto/cena na tela inicial, 3 atalhos no painel rápido e
  os controles do menu de energia. Tudo pela API com o token do app (papel x
  risco no servidor; ponto com risco ou `confirm` abre o app para confirmar,
  e nos controles o Android pede a confirmação).
- Avisos: botão que comanda um ponto e barra de progresso (`docs/push.md`).
- Editor do painel no app: reordena seções e widgets, tira e põe widgets do
  catálogo e salva rascunho ou publica.
- Spec: `spec/requests/app2_spec.rb`.

## App 0.3 (app3)

- Telas nativas de Diário (`/sites/:id/logbook`), Histórico
  (`/sites/:id/history`) e Mapa (`/sites/:id/map`), as mesmas da web.
- Diário: "Perguntar sobre este período" (issues#153). O `GET /sites/:id/logbook`
  traz `meta.ask` = `{ready, energy}` (há provedor de IA; o local mede energia):
  sem `ready`, a caixa vira aviso; `energy` liga a sugestão de consumo. A pergunta
  vai no `POST /sites/:id/ask` com `question` e, opcionais, os filtros da tela
  com os nomes do `GET logbook` (`period`, `from`, `until`, `area_id`,
  `device_id`, `point_id`, `user_id`, `q`, `sources[]`); a resposta segue
  `{answer, provider, model}` e o erro do provedor, 503 `ai_unavailable`. Sem os
  filtros, o ask é o do card do painel.
- Painel: widgets `energy_flow`, `energy_breakdown`, `energy_compare`,
  `floorplan` e `map` desenhados no app (cada um por
  `WidgetRegistry.register`). Tema: cada visão do `GET /dashboards/:id` traz
  `theme_now` ({key, label, accent, accent2, glass, night, image, blur}), o
  tema que vale agora (painel + visão, o de noite das 18h às 6h no fuso do
  local); o app pinta pelas cores que vierem, então tema novo no servidor
  (`Dashboards::Themes::PLUGINS`) já aparece sem versão nova do app.
- Alertas de detecção: `GET /sites/:id/detections` (lista com quadro, filtro
  por tipo e câmera, cursor `before`). O quadro de uma detecção antiga sai de
  `/points/:id/snapshot?event=<id>` quando o plugin guarda por evento
  (`Integrations::Plugin.event_snapshots?`, hoje o Frigate); nos outros, só a
  detecção de agora tem quadro. O app avisa (notificação local com o quadro)
  quando uma detecção chega pelo tempo real com o app aberto ou em segundo
  plano; com o app fechado, o aviso vem da automação "Câmera detectou" +
  "Avisar" com quadro (push).
- Spec: `spec/requests/app3_spec.rb` (plugin de câmera falso e tema falso por
  `stub_const`).

## Telas do servidor (appweb)

Toda tela da web abre no app, nativa (sem WebView): o servidor faz o pedido à
web por dentro, com a pessoa do token, e transcodifica o HTML da mesma view
que o navegador recebe em blocos (`AppScreen::Transcoder`); o app desenha os
blocos com o Lista Clara (`lib/features/server_screen/server_screen.dart`).
Formulário de plugin (integração, helper, gatilho/condição/ação do editor de
automação, ponte, satélite…) chega ao app pela própria partial da web: não há
tela fixa por tipo no app, e plugin novo aparece no app sem versão nova.

| Para quê | Onde |
|---|---|
| Abrir uma tela | `GET /api/v1/screen?path=/configuracoes/saude` → `{data: {page}, meta: {status}}` |
| Enviar um formulário ou link com método | `POST /api/v1/screen {path, method, fields: [[nome, valor], …]}` → a tela seguinte (segue o redirect com o flash) |
| Abrir no navegador já logado (OAuth, passkey, envio de arquivo, download) | `POST /api/v1/screen/bridge {to}` → `{url}` de uso único (2 min) em `/entrar/ponte` |

- `page`: `title`, `subtitle`, `back`, `actions` (botões do cabeçalho),
  `flash` (`[{tone, text}]`), `menu` (o menu lateral) e `blocks`. Blocos (`t`):
  `heading`, `para` (`runs` com negrito/mono/apagado/link/selo), `badge`,
  `icon`, `image`, `qr` (`s` = conteúdo, `label` = nome para o leitor de
  tela: elemento da web com `data-qr`, ex. o QR de pareamento da ponte Matter;
  o SVG do QR em si é descartado e o app desenha com `SsQrCard` +
  `QrImageView`), `card`, `row`/`col`, `list`/`item`, `table`, `details`,
  `code`, `divider`, `link` (`kind` de botão, `method`, `confirm`, `ext`,
  `bridge`), `form` (`action`, `method`, `hidden`, `confirm`), `field`
  (`kind` = tipo do input, `name`, `label`, `hint`, `options`, `value`,
  `checked`, `required`), `submit` (`s`, `icon`, `name`, `value`, `kind`,
  `confirm`; o botão-barra `Ss::MorphButtonComponent(variant: :bar)` vem com
  `morph: "bar"`, `done` e `failed`, e o `s` sai do `data-ss-morph-label-value`:
  o app desenha o `SsMorphButton(variant: bar)`, com a confirmação antes, e
  termina em ✗ quando a resposta tem status 400+ ou aviso de erro, como o 422
  do backup e do atualizar; issues#391), `subnav`, `frame` (turbo-frame com src),
  `poll` e `reload` (o que a web faz por JS). Tipo desconhecido: o app desenha
  os filhos.
- Troca de local (Diário, Histórico, Mapa): na web fica no menu da moldura
  (`tenants:` do `Ss::AppShellComponent`, fora do `main`); o `page` traz ela
  como o primeiro bloco, um `subnav` com o local atual em `current`.
- Só abre rota do escopo web; sessão, senha, convite, OAuth do Alexa, idioma
  e primeira configuração ficam de fora (`AppScreen::DENY`). Quem pode o quê é
  o controlador da web (papel no local, dono, administrador).
- O pedido interno usa a pilha de middlewares sem o executor (o da API já
  roda), marca `env["ma.app_user_id"]` (só por dentro; nenhum cabeçalho chega
  lá) e não passa pelo CSRF.
- Ícone: o `icon()` da web marca `data-icon` no SVG; o app troca pelo Material.
- Para a view ficar boa no app: cabeçalho pelo `web/shared/header`, campos com
  `label for`, botão com `ss-btn-*`, card com `ss-card`; o que for só do
  navegador leva `data-app="skip"`.
- Spec: `spec/requests/appweb_spec.rb` (todas as telas de configuração abrem,
  formulário de plugin falso por `stub_const` vira campos e cria, link de uso
  único). `APPWEB_DUMP=dir` grava as páginas que viram as fixtures do app
  (`test/fixtures/screens/`, `test/appweb_test.dart`).

## App do celular: Onda D (appweb)

- **Tag NFC/QR (D4):** o conteúdo da tag é `minhaautomacao://tag/<id>`. O
  Android abre o app (intent `VIEW`/`NDEF_DISCOVERED`), que manda
  `POST /api/v1/mobile_devices/:id/tag {tag}`; o evento `tag_scanned` dispara
  o gatilho "Tag lida (NFC ou QR)" (`TagTrigger`, filtro opcional pelo id;
  `{{ trigger.tag }}`, `{{ trigger.user }}`, `{{ trigger.device }}`). No app:
  Mais → Tags NFC e QR (endereço para gravar e "Testar agora").
- **Sensores do Android (D1):** ligando "Aparelho" em Sensores do celular, o
  app manda `next_alarm`, `dnd`, `ringer`, `volume`, `storage_free`,
  `interactive`, `power_save` e `network` (plugin local `packages/ma_phone`,
  sem permissão extra). Sensor novo = entrada em `MobileAppPlugin::SENSORS`
  (o controller aceita qualquer chave do registro).
- **Comando no celular (D2):** campo "Comando no celular (app)" do Avisar
  (`tts`, `dnd_on`, `dnd_off`, `silent`, `vibrate`, `normal`, `volume_max`,
  `volume_mute`) vai no push como `command`; o app executa em vez de mostrar
  (também com o app fechado: o plugin vale no isolate do push). `tts` fala o
  título e a mensagem. Sem acesso ao "Não perturbe" o aviso aparece normal.
- **Assistente do Android (D5):** o app responde a `ASSIST`/`VOICE_COMMAND`
  (escolher em Configurações do Android → Apps padrão → Assistente) e abre a
  folha de voz do local.
- **Quiosque (D6):** Mais → Modo quiosque: tela cheia, sempre ligada e sem
  abas; sair pelo botão discreto no canto.

## App nativo: Onda D completa (appweb2)

- **Câmera ao vivo (D3):** `POST /api/v1/points/:id/webrtc` (corpo = oferta
  SDP, `Content-Type: application/sdp`) → resposta SDP do go2rtc; a mesma
  troca da web (`/cameras/:id/ao-vivo`), com o token do app e o papel do local.
- **Pipelines e palavra de ativação (D5):** `GET /api/v1/sites/:id/assist/pipelines`
  (`{id, name, preferred, language, wake, wake_names}`) e
  `POST /api/v1/sites/:id/assist/wake` (multipart `audio` WAV 16 kHz até 1 MB,
  `pipeline_id?`) → `{detected, name}` pelo motor `wake` do pipeline (qualquer
  plugin de `Assist::Engines` com `detect`). `POST /assist` já aceitava `pipeline_id`.
- **Sensores com permissão e geofence (D1):** `steps`, `activity`
  (`parado/andando/correndo/bicicleta/veiculo/desconhecido`), `bluetooth`,
  `bt_devices` (lista de nomes), `call` (`livre/tocando/em_chamada`) e `light`
  em `MobileAppPlugin::SENSORS`; o controller aceita lista em qualquer sensor
  do registro. A resposta do registro/sensores traz `zones` (casa e helpers
  Zona com centro e raio) para o geofence do Android; ao entrar/sair o celular
  manda a localização e o servidor resolve a zona como sempre.
- **Passkey no app (Credential Manager):** `GET /me/passkeys/options` +
  `POST /me/passkeys {credential, name}` (criar) e `POST /auth/passkey/options`
  → `{challenge_id, options}` + `POST /auth/passkey {challenge_id, credential}`
  → tokens (entrar). A origem aceita é `android:apk-key-hash:<sha256>` do
  certificado do app, configurado em `ANDROID_APP_CERT_SHA256` (impressões
  `AA:BB:…` separadas por vírgula); com ela o servidor publica
  `/.well-known/assetlinks.json`. O RP é o domínio do pedido (passkey exige
  HTTPS e domínio: pelo IP da rede de casa não funciona).
- **Arquivo pelo seletor nativo:** `POST /api/v1/screen` em multipart
  (`path`, `method`, `fields` em JSON e `files[<campo>]`) vira o mesmo
  multipart que o navegador manda para a tela da web (`AppScreen.multipart`).

## Painel por dado (11/2026)

O app só desenha o que o servidor resolveu (`docs/dashboards.md`, "Painel por
dado"): as pílulas do cartão de área vêm em `data.facts` (texto, ícone, tom e
`url`; sem `facts`, servidor antigo, os cinco itens de antes), o selo e o
contador usam `data.caption` e `data.drill_url`, qualquer widget pode trazer
`style` (tom e selo, `WidgetDecor`) e `stale` ("dado velho"), e cada visão traz
`hero_now` (título e linha de cima do topo). Tocar num item ou número abre a
lista dos pontos (`/paineis/:id/w/:wid/pontos`) como tela do servidor.

## Salto do quiosque (minhasuite/issues#411)

- `GET /panel_devices/current` ganha `jump_stream`: o nome assinado do stream só do aparelho (nulo para aparelho
  desconhecido ou sem "Pontos que chamam um painel"). O app assina no `/cable` (`PointsChannel`, o mesmo socket do
  local) e recebe `<turbo-stream action="panel_jump" dashboard-id site-id view seconds>`. Abre o painel/visão com o
  papel de quem está logado (erro ou 404 = ignora), volta depois de `seconds` ao passo do rodízio ou ao painel fixo;
  vale o último. Só no modo quiosque, como o rodízio.

## Rodízio do quiosque (minhasuite/issues#409)

- `GET /panel_devices/current` (com o `X-MA-Device` de sempre) → `{id, name, steps: [{dashboard_id, site_id, view,
  seconds}], effect, resume_s}`: o rodízio do aparelho atual, já filtrado pelo papel da pessoa em cada local
  (`Dashboards::Rotation`: painel ou visão que sumiu ou que a pessoa não vê não vem). Aparelho desconhecido ou sem
  passos = `steps: []` (200), com `effect: "fade"` e `resume_s: 60`. Só o token do app; chave de integração = 403.
  O `GET /dashboards/:id` não muda (nem o ETag): o app antigo segue igual.
- O app só obedece, e só no modo quiosque: cada passo abre o painel (troca de local se precisar) e a visão do passo
  (nula = a que abre), fica `seconds` e passa ao próximo, com laço. A troca usa o `SsSwap` do componentes_ui com o
  `effect` (registro `SsSwapEffects`; animações do sistema desligadas = sem efeito). Toque pausa (o toque não aciona
  o painel); `resume_s` sem toque volta do mesmo passo. Com o protetor ativo (tela escurecida), para e volta do mesmo
  passo ao acordar. O painel que sai deixa a árvore e a câmera ao vivo dele fecha.

## Câmeras (cameras2)

- `GET /sites/:id/cameras` → `[{id, name, device, area, quality, features: {live, talk, ptz, playback}}]`.
  Aparelho (`X-MA-Device`) em modo leve de câmeras (minha-automacao-app#29): mais
  `meta: {camera_mode: "still", snapshot_interval: 5}` (grade no quadro, ao vivo um por vez, HLS primeiro, sem
  WebRTC). Sem `meta` = `live` (o de sempre). No painel, o widget `camera` com `mode: "still"` (pedido pelo widget
  ou forçado pelo aparelho, depois do cache) traz `snapshot_interval` e não abre o ao vivo sozinho
  (`docs/dashboards.md`, "Modo leve de câmeras").
- `GET /cameras/:id/hls` → `{url}`: caminho assinado (`/cameras/:id/hls/<token>/stream.m3u8`,
  6 h) do ao vivo; o app soma a raiz do servidor e toca no `video_player`. É o caminho de fora
  de casa (o WebRTC só tem mídia na rede de casa): `LiveCamera` tenta WebRTC e, sem vídeo em
  4 s, vai ao HLS.
- `GET /cameras/:id/timeline?day=AAAA-MM-DD` → `{day, from, to, time_zone, available,
  recordings: [{from, to}], events: [{from, to, kind, label}], error}`.
- `POST /cameras/:id/playback` `{start, replace?}` → `{stream, start, url}` (HLS da gravação);
  `DELETE /cameras/:id/playback?stream=` para. Detalhes em `docs/cameras.md`.

## Busca e painel sob demanda (11/2026)

- Lupa no topo do Início abre a busca nativa: `GET /api/v1/search?q=` (sem `q`, os
  recentes), grupos e ordem do servidor, ação rápida pelo `action` (POST com `body`,
  confirmação com `confirm`/`confirm_title`), `target` abre ponto (folha) e painel/visão
  no próprio Início, o resto pela tela do servidor (`url`); `POST /api/v1/search/recent`
  ao abrir/executar. Formato em `docs/busca.md`.
- O Início pede `GET /api/v1/dashboards/:id?lazy=1`: só a visão aberta vem resolvida; a aba
  com `lazy: true` pede `?lazy=1&view=<id>` ao aparecer e junta visão e `points`.

## Entrar na TV sem digitar (minha-automacao-app#35)

Na TV, digitar e-mail e senha com o controle é lento, e o Google não abre no Fire TV. A TV mostra um código curto e
um QR; alguém já logado confirma no celular (app: Mais → "Entrar numa TV") ou no computador (`/tv`), e a TV recebe
os tokens sozinha. É o fluxo de aparelho do RFC 8628, com o envelope de sempre (`{data}` / `{error:{code,message}}`).

| Passo | Pedido | Resposta |
|---|---|---|
| A TV pede o código (público) | `POST /api/v1/auth/tv/start {device_name?}` | `201 {device_code, user_code: "ABCD-1234", verification_url: ".../tv", verification_url_complete: ".../tv?codigo=ABCD-1234", device_name, expires_in: 600, interval: 5}` |
| A TV consulta a cada `interval` s (público) | `POST /api/v1/auth/tv/poll {device_code}` | pendente `400 authorization_pending`; recusado `403 access_denied`; vencido, já usado ou desconhecido `410 expired_token`; aprovado `200` com o corpo do login (`access_token`, `refresh_token`, `token_type`, `access_expires_at`, `refresh_expires_at`, `user`) |
| O celular mostra o nome da TV (token do app) | `GET /api/v1/auth/tv/lookup?user_code=` (ou o approve com `decision: "lookup"`) | `{device_name, expires_at}` de código pendente |
| O celular confirma ou recusa (token do app) | `POST /api/v1/auth/tv/approve {user_code, decision: approve\|deny}` | `{status: approved\|denied, device_name}` |

- **Códigos:** `user_code` tem 8 caracteres de um alfabeto sem 0/O/1/I, mostrado como `ABCD-1234`; o servidor aceita
  com ou sem hífen e em minúsculas. `device_code` é secreto (só a TV vê). Os dois ficam só em digest SHA-256
  (`tv_logins`, sem tenant). Vencem em 10 min; linhas vencidas há mais de um dia somem no próximo start.
- **Erros do approve/lookup:** sem login `401`; chave de integração (`X-Api-Key`) `403`; código desconhecido, vencido
  ou já decidido `422 invalid_code` com a mesma mensagem ("Código inválido ou vencido…"), sem dizer se existiu;
  `decision` fora da lista `422 invalid_decision`.
- **Uso único:** aprovar e trocar por token são UPDATE condicionais; dois polls ao mesmo tempo dão um token só (o
  segundo leva 410). Pessoa desativada entre o approve e o poll: 410 e nenhum token.
- **Limites (Rack::Attack, por IP, 429 `rate_limited`):** start 10/min; poll 30/min (folga para mais de uma TV na
  mesma rede); approve + lookup da API + o POST de `/tv` (e o GET `/tv?codigo=`, que também consulta) somados
  10 a cada 5 min.
- **Sessão:** o token sai pelo mesmo `issue` do login (`method: "tv"`, `device_name` = o nome que a TV mandou no
  start), então aparece em `GET /api/v1/me/sessions` com o nome da TV e se encerra por `DELETE /me/sessions/:id`;
  o `SecurityWatch` avisa da entrada nova como em qualquer login.
- **Por que não pede a senha de novo:** quem confirma já está logado, o approve é um pedido autenticado como os
  outros e o aviso de entrada nova chega na hora. O risco de phishing (alguém manda o QR para a pessoa aprovar) fica
  coberto pela confirmação com o nome da TV e por o GET de `/tv` nunca aprovar nada (só o POST com CSRF).
