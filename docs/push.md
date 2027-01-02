# Avisos, push e PWA (Lote 1)

O aviso (`Notification`) é o registro que todo canal leva. A ação "Avisar"
(e as regras de aviso e de alerta) declara o que quer e cada canal usa o que
suporta.

## O que um aviso pode pedir (`Notifier::FEATURES`)

| Recurso | Na ação `notify` | In-app | Push (Web Push) | Push (FCM, app F7) | Alexa |
|---|---|---|---|---|---|
| texto | `title`, `message` | sim | sim | sim | fala título + corpo |
| botões | `buttons` (até 3 {id, title}) | sim | sim (o Chrome mostra até 2 no Android) | leva no `data` | ignora |
| imagem | `camera` (quadro agora) ou `image_url` | sim | sim (URL assinada, 7 dias) | leva no `data` | ignora |
| link ao tocar | `url` (`/paineis/...` ou `https://`) | botão "Abrir" | abre ao tocar | leva no `data` | ignora |
| tag | `tag` | substitui o anterior não lido (e é a chave de "juntar" quando o bloco pede `merge`) | substitui no aparelho | leva | ignora |
| prioridade | `priority` | — | `critical` = fica até tocar, nunca agrupa; `high`/`critical` = urgência alta | leva | ignora |
| validade | `ttl` | — | TTL do Web Push | leva | ignora |
| fixo | `sticky` | — | fica até tocar (`requireInteraction`) | leva | ignora |
| grupo | `group` | — | **não existe na Web**: ignorado | leva | ignora |
| progresso | `progress` (Liquid → 0–100, ex.: `{{ points["robo.progresso"].value }}`) | — | **não existe na Web**: ignorado | barra contínua; com `tag` atualiza no lugar; 100 encerra | ignora |
| apagar | `clear` + `tag` | marca como lido | fecha a notificação | dado `clear` | — |

Botão que comanda (app2): `fechar: Fechar -> garagem.portao pulse` no editor
(ou `{id, title, point, command, value}` no JSON). Ao tocar, o servidor manda
o comando como a pessoa, com a regra de papel x risco da API (origem "botão
do aviso"). Vale para o app, a PWA e o sino, porque tudo passa por
`Notification#respond!`.

**Permissão e confirmação dos botões de comando** (minha-automacao-app#40): quem não
pode comandar o ponto do botão (`Notification#action_allowed?`, a mesma regra papel x
risco do `run_command`) **não vê** o botão (o `NotificationSerializer` recebe a pessoa
pelos `params` nos endpoints de `/api/v1/notifications`, a central da web usa o mesmo
método e a TV recebe já filtrado) e, se responder mesmo assim, a resposta **não é
gravada**: sem `responded_at`, sem o evento `notification_action` e o aviso segue
aberto para os outros. `POST /api/v1/notifications/:id/respond` devolve **403
`forbidden`**, `POST /push/resposta` devolve 403, a web mostra o alerta "Seu papel
neste local não permite isso" e nos mensageiros (`Messenger.respond` → `:forbidden`,
pela pessoa que ligou a integração) o Telegram responde "Sem permissão para isso." no
botão, o ntfy recebe 403 e o WhatsApp segue 200 para a Meta, sem gravar. Cada item de `actions` traz `confirm` e
`confirm_title`: preenchidos quando o botão comanda um ponto sensível ou crítico ou com
`point.confirm` (`confirm` = `point.confirm` ou "Acionar <nome>?",
`confirm_title` = o rótulo do risco, a mesma regra do `dw_confirm`), nulos no botão sem
ponto (só dispara automação) e no `ma-ia-*`. O app e a web pedem confirmação com esses
textos antes de responder. Sem campo novo no editor nem na DSL; sem pessoa (outros usos
do serializer), os botões saem todos, como antes.

Destinatário (`to`): `admins` (padrão, dono e administradores), `user:<id>`
(todos os aparelhos da pessoa) ou `role:<papel>` (quem tem pelo menos o papel
no local; `role:guest` = todos do local). Uma notificação por pessoa.

## Canais e transportes (aberto para extensão)

- **Canal** = plugin em `Notifier::Channels` (`Notifier::CHANNELS`):
  `owns?(canal)`, `choices(site)`, `label(canal)`, `capabilities` e
  `deliver(canal, notificações)` (+ `clear(notificação, tag)` e `default`
  opcionais). Telegram, e-mail, SMS ou WhatsApp entram assim, sem tocar no
  Notifier, na ação "Avisar" nem no editor (as opções vêm de `choices`).
- **Transporte de push** = módulo em `Push::TRANSPORTS` (`Browser`, `Fcm`, `Tv`):
  `configured?`, `capabilities`, `deliver(user, message)` e `clear(user, tag)`.
  `Push::Message#to_h(capabilities)` corta o que o transporte não suporta.
  O FCM leva ao app F7 (Android) uma mensagem **só de dados** (`type:
  notification`, `title`, `body`, `actions` em JSON, `token`, `image`, `tag`,
  `priority`, `group`, `url`, `notification_id`): o app monta a notificação,
  inclusive fechado. iOS recebe a notificação do sistema + os dados. Detalhes
  em `docs/app.md`.
  Ligado no Dell e na VPS (projeto Firebase `minha-automacao-114798`,
  conta `fcm-sender@` só com o papel do FCM); testado no emulador com o app em
  segundo plano e com o processo encerrado, resposta pelo botão registrada.
- Spec: `spec/services/lote1_spec.rb` registra um canal e um transporte falsos
  por `stub_const` e prova que funcionam sem mudar o núcleo.

## Avisos na tela da TV (`Push::Tv`, minha-automacao-app#30)

O Fire TV não tem FCM e o Android TV não mostra notificação por cima do que está
passando. A TV recebe o aviso pelo **/cable**, com o app aberto ou em segundo plano.

- **Registro**: a TV é um `DeviceToken` com `platform: "tv"` e, como token, o id de
  instalação gerado pelo app (`POST /api/v1/device_tokens {token, platform: "tv"}`,
  `DELETE` remove, como no celular). Na TV o app não pede token FCM, e o `Push::Fcm`
  só lê `android`/`ios` (`DeviceToken.mobile`). Assim não chega aviso em dobro no
  Android TV que tem Play Services.
- **Stream por aparelho**: o app assina `TvChannel` com `{token: <id de instalação>}`
  na conexão do app (`?access_token=`). Aparelho de outra pessoa ou que não é TV é
  recusado. A cada minuto, como no `ApiChannel`, pessoa desativada ou aparelho removido
  ou reatribuído para o stream (`tv:<id do DeviceToken>`). `User#disable!` derruba a
  conexão.
- **Mensagem** (`Push::Tv.payload`): `{type: "notification", notification_id, title,
  body, image, tag, priority, display_s, action_token, actions, alert_id}`. `display_s` = 8 para normal e
  importante, nulo para crítico (fica até o OK). `actions` (minha-automacao-app#40): os
  botões próprios ainda respondíveis que a pessoa da TV pode tocar, `{id, title, confirm,
  confirm_title}`, sem o Correto/Falso alarme; `alert_id`: o alerta do aviso, só se
  ainda aberto e sem ciente. O app responde pelo `POST /api/v1/notifications/:id/respond`
  e dá ciente pelo `POST /api/v1/alerts/:id/ack`; o aviso com botões fica na TV até o OK
  ou o Voltar. O "Ciente" do crítico manda
  `ma-read` em `POST /push/resposta` com o `action_token`. O reenvio do
  `CriticalRepeatJob` vem com a mesma tag e o app troca o cartão sem duplicar.
- **Regras**: o transporte passa pelo `Push.deliver`, então silêncio, "silenciar",
  "só no resumo" e prioridade valem como no celular (crítico fura). Só transmite para
  TV com **"Mostrar na TV"** ligado (`device_tokens.show_on_tv`, em Meus aparelhos, na
  web e no app pelo AppScreen). Pessoa sem TV não escreve nada no Solid Cable.
- **Lido em outro aparelho**: ao gravar `read_at` (`after_update_commit` do
  `Notification`; `respond!`/`evaluate!` e os "marcar todas" da API e da web chamam
  `Push::Tv.read`/`read_ids` à mão, porque gravam com `update_all`), a TV de quem
  recebeu ganha `{type: "clear", tag, notification_id}` e o cartão some. Web Push e FCM
  não mudam.
- **Quem recebe**: o que a pessoa logada na TV recebe (`Push.recipients`). Aviso sem
  pessoa vai só para dono e administradores, então uma conta de **membro** na TV da sala
  recebe só os avisos dela, não os da casa.
- **Reconexão**: o app reconecta sozinho (espera crescente até 30 s, token novo) e, ao
  voltar, pede `GET /api/v1/notifications?level=critical&unread=1` para mostrar o
  crítico não lido perdido (o mais recente das últimas 24 h).
- **Câmera ao vivo no cartão** (minha-automacao-app#39): a ação "Avisar" das
  automações tem "Na TV, abrir a câmera ao vivo" (`tv_camera`) e "Tempo aberta (s)"
  (`tv_camera_s`, de 10 a 120, padrão 30), gravados no `data` do aviso. O payload ganha
  `camera: {point_id, name, open_s}` só quando o ponto existe, tem capacidade `stream` e
  a pessoa da TV tem papel no local dele (`site.role_for(user)`, qualquer papel: a mesma
  regra da tela de câmeras). Senão o aviso sai sem `camera`, igual ao de cima. FCM, Web
  Push e o `Message#to_h` não mudam; as regras simples (NotifyRule/AlertRule) não têm
  esse campo.
  - **Reenvio do crítico sem câmera**: o `Notifications::Repeat.run` chama o
    `SendPushJob` com `repeat: <passo>` (vira `Push::Message#repeat?`) e o `Push::Tv`
    não põe `camera`. Não dá para usar o `data["repeat"]` como marca: ele já vale 1
    antes do primeiro push (o `Repeat.start` grava junto). Assim a câmera não reabre
    nem reinicia a cada repetição.
  - **No app**: o vídeo abre no `image:` do cartão (384 dp) pelo mesmo `LiveCamera` da
    tela de câmeras (`POST /points/:id/webrtc` ou `GET /cameras/:id/hls`, que já exigem
    papel no local). Fecha no `open_s`, pelo Voltar, pelo `clear` (lido em outro
    aparelho ou "só apagar" pela tag) e pelo Ciente; ao fechar, a conexão e o player
    saem, sem segurar vaga do `Cameras::Streams` nem RTSP. Mesma tag e mesma câmera
    reiniciam a contagem; tag ou câmera diferente troca; no máximo uma aberta na TV.
    Sem a permissão de sobrepor, a notificação do sistema sai sem câmera.
- Specs: `spec/services/push_tv_spec.rb`, `spec/channels/tv_channel_spec.rb`,
  `spec/requests/tv_avisos_spec.rb` e `spec/services/tv_camera_aviso_spec.rb`.

## Mensageiros: Telegram, WhatsApp e gateway HTTP (Pacote 4)

Canal `messenger:<id da integração>` (`Notifier::Channels::Messenger`):
toda integração cujo plugin responde a `send_message(integração,
notificação)` aparece nos canais do aviso como "<tipo>: <nome>". Mensageiro
novo = plugin de integração com `send_message` (+ `webhook(integração,
request)` se recebe respostas); nada muda no Notifier, na ação "Avisar" nem
no editor. Uma mensagem por aviso (o destino é a conversa da integração).
Falha = integração "Com erro" (os outros canais seguem). Cada um tem
formulário em Integrações, "Enviar teste" no Reconfigurar e as credenciais
cifradas (`integrations.credentials`).

| | Telegram | WhatsApp (API oficial) | Gateway HTTP |
|---|---|---|---|
| Conta | bot da pessoa (token do @BotFather) | app da Meta da pessoa: token, Phone number ID, número que recebe | endereço, método, cabeçalhos e corpo em Liquid |
| Texto + link | sim | sim | `{{ text }}`, `{{ url }}` |
| Imagem do aviso | `sendPhoto` (envio do anexo) | mídia enviada à Meta (`/media`) | `{{ image_url }}` (assinada) ou `{{ image_base64 }}` |
| Botões | teclado embutido | até 3 botões de resposta (título até 20) | — |
| Respostas | leitura no worker (`getUpdates`, padrão) ou webhook | webhook da Meta | — |

- **Telegram**: "Achar meu chat" lê o `getUpdates` (a pessoa manda uma
  mensagem ao bot antes) e lista as conversas. Respostas: sem endereço
  público, `Integrations::TelegramPlugin.listen` no worker faz espera longa
  (20 s) e confirma pelo `offset` (`TELEGRAM_LISTENER=off` desliga); com
  "Receber por webhook", `setWebhook` para `https://APP_HOST/mensageiros/:id`
  com `secret_token` próprio (cabeçalho conferido). Só vale o botão tocado na
  conversa configurada. O token vai no caminho da API: nunca aparece em erro.
- **WhatsApp**: a Meta só aceita mensagem livre até 24 h depois da última
  mensagem da pessoa para o número. Com "Modelo" (aprovado na Meta, texto com
  o parâmetro 1) o aviso sai sempre, mas sem foto nem botões. Respostas: no app
  da Meta, webhook `https://APP_HOST/mensageiros/:id`, token de verificação
  mostrado no Reconfigurar, campo `messages`; o POST só vale com
  `X-Hub-Signature-256` do segredo do app e do número configurado.
- **Gateway HTTP**: Evolution API, CallMeBot, ntfy, Gotify ou qualquer API,
  sem caso especial. Variáveis `title`, `message`, `text`, `url`,
  `image_url`, `image_base64`, `buttons`; filtro `json` (`{{ text | json }}`)
  e `url_encode`. Passa pelo `SafeHttp` (servidor na rede de casa: libere o
  IP em Configurações → Sistema).
- Botão do mensageiro → `Notifier::Channels::Messenger.respond` → mesma
  `Notification#respond!` do push (uma vez; gatilho "Resposta de aviso").
  Quem responde: quem ligou a integração (`settings.user_id`), senão a dona
  do aviso, senão o dono da instalação.
- `GET|POST /mensageiros/:id` (`MessengerWebhooksController`): sem sessão; o
  plugin valida tudo, sem plugin com `webhook` = 404.
- Spec: `spec/services/pacote4_messengers_spec.rb` (WebMock em tudo e um
  mensageiro falso registrado por `stub_const`).

## ntfy (apps, 11/2026)

`Integrations::NtfyPlugin` (servidor do app `ntfy` do catálogo ou o ntfy.sh):
endereço, tópico (`[\w-]{1,64}`), token (cifrado, Bearer) e prioridade.
Publica JSON na raiz do servidor pelo `SafeHttp` (`topic`, `title`,
`message`, `priority`, `click`, `attach` só com https). Botões (até 3) viram
ações `http` do ntfy para `https://APP_HOST/mensageiros/:id` com o cabeçalho
`X-MA-Token` (segredo próprio da integração, gerado no salvar) e a
referência no corpo; sem `APP_HOST`, sem botões. Spec só com WebMock.

## Minha Eva (issues#322, 12/2026)

`Integrations::EvaPlugin`: os avisos e alertas do canal chegam na aba Avisos do
app da Minha Eva (a assistente da suíte). É um mensageiro como os outros
(`messenger:<id>`), sem mudança no `Notifier` nem no `Messenger`.

- **Ligar por código**: a pessoa gera na Eva (Produtos ligados) um código de 6
  caracteres e cola em Integrações → Minha Eva. Ao salvar, o MA chama
  `POST {MINHA_EVA_URL}/api/v1/instalacoes` `{"codigo"}` pelo `SafeHttp`, sem
  autenticação; o 201 traz a `chave` (sai uma vez) e a `conta`, guardadas cifradas
  nas `credentials` da integração. O código não fica guardado. 400/404/410/422 =
  "Código inválido ou vencido. Gere outro na Minha Eva."; rede, 429 e 5xx =
  "Não deu para falar com a Minha Eva. Tente de novo." (nada é gravado). Reconfigurar
  = código novo (troca a chave). Endereço: `https://eva.minhasuite.com`, ou a
  variável `MINHA_EVA_URL` do `.env` (só para teste; `config/secrets/server_env.list`).
- **Perguntas da Eva (issues#323)**: na mesma troca vão `instalacao: {id, nome}`
  (`Tenant#eva_instalacao_id`, o `conta_id` do vínculo na Eva) e, com endereço
  público sob `*.minhasuite.com`, o `endereco`, uma chave só `read` ("Minha Eva
  (perguntas)") e os `locais` que quem ligou vê. A Eva pergunta o estado pelas
  rotas `/api/v1/eva` (só leitura; docs/api-integracoes.md). O `EvaInboxSyncJob`
  reenvia tudo por dia em `PATCH /api/v1/instalacao`. O Dono revoga a chave em
  Configurações → Chaves (o reenvio vai sem endereço e a Eva fica só com avisos;
  não é reemitida sozinha); remover a integração também revoga a chave de leitura.
- **Comandos pela Eva (issues#330)**: com `bin/rails "eva:comandos[ligar]"` a mesma
  chave ganha `command` e a Eva passa a preparar comandos (luzes, brilho, ar, cenas)
  com cartão de confirmação; portão, fechadura, sirene, alarme e o que é sensível
  ficam só no MA. Detalhe em docs/api-integracoes.md, "Comandar pela Eva".
- **Quem liga e desliga**: só o dono e o administrador da instalação (papel "Dono"
  no local, `manage_action :admin` do plugin). O técnico não vê no catálogo, não
  reconfigura nem remove. Remover a integração no MA **não** avisa a Eva (o vínculo
  fica lá até a pessoa desligar ou a chave ser recusada).
- **Envio**: o `send_message` só põe o `EvaEventJob` na fila com o id da integração
  e o do aviso (nunca título nem texto). O job manda
  `POST {MINHA_EVA_URL}/api/v1/eventos` com `X-Api-Key: <chave>` e o corpo
  `{chave, assunto, urgencia, titulo, texto, link?, conta}`:
  - `chave` = `ma:<id do aviso>` (a Eva ignora o repetido; aviso juntado pelo
    "Menos ruído" mantém o id e não chega de novo);
  - `assunto` = o tipo do aviso (`alerta`, `aviso`, `automacao`, `resumo_diario`...),
    sempre `[a-z0-9_]+`;
  - `urgencia` = `alta` para alerta (tipo `alerta` ou com `alert_id`) e aviso
    crítico (`data["priority"] = "critical"`); `normal` no resto (o "Importante"
    também);
  - `titulo` até 120 e `texto` até 500 caracteres (cortados aqui; sem corpo, o
    texto é o título);
  - `link` só quando o endereço público da instalação é `*.minhasuite.com`
    (`APP_HOST` ou o túnel ligado, como o da central `ma-<nome>.minhasuite.com`):
    o endereço absoluto https da tela do aviso (`data["url"]`). Fora disso, sem
    link (a Eva recusaria). Link absoluto do aviso só passa se for https sob
    `*.minhasuite.com`;
  - não vão: imagem, botões, nível de silêncio, nome do local nem nada do aparelho.
- **Falhas**: 2xx = enviado (e a integração volta a "ok"); rede, 429 e 5xx = nova
  tentativa em 5 s, 30 s e 2 min (`Transient::WAITS`) e, esgotadas, a integração
  fica com erro; 401/403 = chave revogada ou vínculo desligado: erro de credencial
  ("Reconfigurar") e sem nova tentativa; outro 4xx = erro na integração, sem nova
  tentativa.
- **Sem conteúdo em log**: título e texto nunca vão para o log, para o meulog nem
  para o erro da integração (só ids e o status HTTP). Em sombra, o `Notifier`
  segura o aviso antes de pôr o job na fila e o `SafeHttp` segura o envio
  (`f10_shadow_spec`).
- Specs: `spec/services/eva_plugin_spec.rb` e `spec/requests/eva_integration_spec.rb`
  (WebMock; nunca chamam a Eva de verdade).

### Caixa da Minha Eva (issues#328)

A Eva não alcança a casa, então a instalação manda à Caixa única da Eva o que pede
ação e avisa quando foi resolvido (`EvaInbox`, `EvaInboxJob`, `EvaInboxSyncJob`;
contrato em `minha-eva/docs/INTEGRACAO.md` §7.4).

- **O que vai**: alerta aberto (sem ciente e sem resolução), chave `alerta:<id>`;
  aviso com botões ainda não respondidos ou avaliação pendente (`pending_actions`)
  e não arquivado, chave `aviso:<id>`, de qualquer nível. Só o que o dono do
  vínculo (quem ligou a Eva, `settings["user_id"]`) vê: `Notification.for_user`
  (aviso sem pessoa entra se ele é admin) e alerta de local em que ele tem papel.
- **Corpo**: `POST {MINHA_EVA_URL}/api/v1/caixa/itens` com a mesma chave da
  instalação, `{chave, acao: abrir|resolver, titulo, tipo: alerta|aviso, criado_em,
  link?}`. Título = nome da regra (alerta) ou título do aviso, até 200; `link` =
  `/alertas` ou `/notificacoes` no endereço público sob `*.minhasuite.com` (fora
  disso, sem link: o app da Eva diz "Resolva no Minha Automação"). Nada de corpo,
  dado, ponto, aparelho ou imagem.
- **Quando**: o gancho é no model, então web, app, API e push dão o mesmo efeito.
  Alerta criado → abrir; ciente (`ack!`) ou resolvido (`resolve!`, auto_resolve) →
  resolver. Aviso criado com botões → abrir; respondido (`respond!`), avaliado
  (`evaluate!`) sem botão restante ou arquivado → resolver; desarquivado com botões →
  abrir com `criado_em` = hora da mudança (a Eva só reabre o resolvido com
  `criado_em` mais novo); título mudado (agrupado pelo `Notifications::Merge`) →
  abrir de novo com a mesma chave. Só marcar lido (tag, `ma-read`) não muda nada.
- **O job lê o estado na hora** (recebe só ids) e manda `abrir` ou `resolver`: a
  fila atrasada nunca reabre o que já foi resolvido. Registro apagado → resolver.
- **Falhas**: conexão 3 s, leitura 5 s. Rede, 429 e 5xx: nova tentativa em 30 s,
  2 min, 10 min, 30 min, 1 h, 2 h, 4 h, 8 h e 8 h (~24 h). 401/403: erro de
  credencial na integração, sem nova tentativa (e os próximos nem chamam). Outro
  4xx: só o status no log. Sem Eva ligada ou em sombra (local ou instalação;
  `Shadow.block!`): não chama.
- **Reenvio**: ao ligar (troca do código) e todo dia às 06:10
  (`eva_inbox_sync` no `config/recurring.yml`), até 50 abertos dos mais novos por
  Eva ligada. Mantém vivo na Eva o que segue aberto (ela apaga o aberto parado depois
  de 7 dias) e recupera a abertura perdida com a casa sem internet.
- Responder os botões ou dar ciente pela Eva fica de fora (a Eva não alcança a casa).
- Spec: `spec/jobs/eva_inbox_job_spec.rb`.

## Resposta aos botões

A primeira resposta vale (`responded_at`/`response`) e vira o evento
`notification_action` (`Automations::Triggers.event`): dispara o gatilho
"Resposta de aviso" e retoma a ação "Esperar resposta do aviso" da mesma
execução. Pelo service worker, `POST /push/resposta {token, action_id}` sem
sessão: o token é assinado com a notificação e a pessoa
(`Notification#action_token`, 7 dias), não serve para outra pessoa nem para
outro aviso e só vale uma vez (409 depois). O app usa o mesmo `POST
/push/resposta` com o `token` que veio no FCM (botão tocado com o app
fechado, sem sessão) e, na lista de avisos, `POST
/api/v1/notifications/:id/respond {action_id}`. Na web, `PATCH
/notificacoes/:id/responder`. O 409 `already_responded` da API traz o aviso relido em
`error.details.notification` (com `response_title` e `responded_by`, quem respondeu);
botão de comando sem permissão = 403 (ver "Permissão e confirmação dos botões de
comando" acima).

## Avaliar alertas: Correto / Falso alarme (issues#128)

A ação "Avisar" com **Pedir avaliação** (`evaluate: true`) grava
`data["evaluate"] = true` no aviso e ganha os botões do sistema
`ma-ia-ok` (Correto) e `ma-ia-falso` (Falso alarme), `Notification::EVAL_OK`/
`EVAL_FALSE`, com títulos no idioma da pessoa. Id de botão próprio não pode
começar com `ma-` (reservado: `ma-mute`, `ma-ia-*`).

- **Vagas**: o total não passa de `Notification::MAX_ACTIONS` (3), então
  "Pedir avaliação" aceita no máximo 1 botão próprio (a validação recusa 2+).
  No push, Correto e Falso alarme vêm **primeiro** (o Chrome mostra só 2: o
  botão próprio aparece no Android e na central). O "Silenciar" (`ma-mute`)
  só entra se sobrar vaga contando os da avaliação, ou seja, nunca junto da
  avaliação. Aviso com avaliação não se junta a outros (`Notifications::Merge`).
- **Independente da resposta**: a avaliação fica em `data["evaluation"] =
  {result: ok|falso, user_id, user, at}`, gravada de forma atômica (só se ainda
  não houver) e vale uma vez (409 no push e na API, "já avaliado" na web). Não
  preenche `responded_at`/`response`: responder a um botão próprio não apaga
  Correto/Falso alarme, e avaliar não apaga os botões próprios.
- **Mesmo caminho**: `Notification#respond!` desvia os ids `ma-ia-*` para
  `evaluate!`, então `POST /push/resposta` (service worker e app fechado, com o
  token de 7 dias), `PATCH /notificacoes/:id/responder` (central e sino) e `POST
  /api/v1/notifications/:id/respond` gravam igual, mesmo sem automação
  esperando. Quem pode avaliar é quem pode responder (`from_action_token`/
  `for_user`). Avaliar marca como lido, dispara `notification_action` com
  `action` = `ma-ia-ok`/`ma-ia-falso` e grava uma linha no conjunto
  **IA retornos** do local (`Notifications::Evaluation`, `docs/dados.md`).
- **Telas**: a central e o sino mostram Correto/Falso alarme enquanto pendente
  e, depois, "Avaliado: Falso alarme, por Fulano". O filtro **A avaliar**
  (`evaluation=pending`, web e API) só aparece quando algum aviso pede
  avaliação. O resumo diário abre com "Avalie os alertas de ontem" (parte
  `Notifications::Digest::Feedback`, com link para a central filtrada).

## Imagem

`camera` captura o quadro do go2rtc no momento do aviso
(`Drivers::Go2rtc.snapshot`) e guarda no Active Storage, anexado à
notificação. O push leva `/push/imagem?t=<id assinado>`, que vence em 7 dias
(`Notification::IMAGE_TTL`); o go2rtc nunca fica exposto. O
`ReadingsMaintenanceJob` apaga os quadros vencidos. Câmera fora do ar: o aviso
sai sem imagem e o trace diz.

## Menos ruído: juntar, silêncio, silenciar e resumo (11/2026)

Tudo é dado (preferência da pessoa, da casa ou do aviso); nenhum canal tem
regra própria. Código em `app/services/notifications.rb` e
`app/services/notifications/`.

**Nível do aviso** = `data["priority"]`: `normal`, `high` (importante) ou
`critical`. Crítico fura o horário de silêncio e o "silenciar", nunca se
junta a outro e no push fica até tocar. Quem dá o nível: a ação "Avisar"
(campo Prioridade), a regra de aviso (`notify_rules.priority`), o alerta
pela gravidade (`Alert::PRIORITY`: info → normal, warning → importante,
critical → crítico; com tag `alerta:<id>`, a etapa seguinte substitui a
anterior no aparelho) e o sensor desatualizado (`Points::Stale`, importante).

Na tela os níveis se chamam **Informativo**, **Importante** e **Crítico**
(valores gravados continuam `normal`/`high`/`critical`), cada um com a linha de
quando usar:
- **Crítico**: segurança ou pessoa (pessoa parada na calçada, vazamento,
  alarme). Repete no push até alguém ver.
- **Importante**: falha ou aberto demais (portão aberto há 10 min, integração
  fora).
- **Informativo**: abriu/fechou, ligou/desligou. Pode ir só para o resumo.
Um mesmo evento com aviso **e** alerta sem espera chega duas vezes: a Saúde dos
aparelhos aponta ("Aviso em dobro", `docs/saude-aparelhos.md`).

**Crítico insiste até ser visto** (issues#120, `Notifications::Repeat`): aviso
crítico criado com o canal push (ação "Avisar", regra de aviso, sensor, câmera)
sem leitura nem resposta tem o push da **mesma** notificação reenviado a cada
`critical_repeat_s` (1, 2, 5 ou 10 min; padrão 2) até `critical_repeat_max`
vezes (0 a 10; padrão 5; 0 desliga), nas preferências da central
(`tenants.settings["notifications"]`, administradores; valor fora das escolhas
volta ao padrão). Não cria registro, não volta a não lido, não fala na Echo nem
manda ao mensageiro: só o push, com a mesma tag (`critico-<id>` sem tag própria)
e `renotify`. Job no Solid Queue (`CriticalRepeatJob`) com o número da
repetição como carimbo em `data["repeat"]` (a próxima esperada; job com outro
número não age, como o `AlertStepJob`). Para quando o aviso é lido (`read_at`,
inclusive pelo toque no push), respondido, arquivado, apagado, com o "só apagar"
da tag (marca lido) ou no limite. Aviso dos administradores é um registro só:
qualquer administrador que vê para para todos. **Fica de fora** o alerta (kind
`alerta` ou `data["alert_id"]`: o `Alert` já repete pela escalada e o
`repeat_s`, e somar daria push em dobro), aviso com progresso e o "só apagar".

**Tocar no push crítico marca lido**: o crítico leva o token de resposta mesmo
sem botões (`Push::Message`). Na PWA, tocar no corpo e fechar a notificação
(`notificationclick`/`notificationclose` do service worker) e, no app Android,
tocar no corpo chamam `POST /push/resposta {token, action_id: "ma-read"}`
(`Notification::READ_ACTION`): só marca `read_at`, não conta como resposta nem
dispara "Resposta de aviso". Bypass do Não perturbe só no app Android
(`docs/app.md`); Web Push e iPhone não têm canal.

**Juntar avisos seguidos** (`Notifications::Merge`): o aviso traz
`merge_key`, `merge_s` (janela, contada do último) e `merge_subject`. Outro
aviso com a mesma chave para a mesma pessoa dentro da janela **atualiza** o
existente em vez de criar outro: título = assunto, corpo = "Aberto às 19:15
e Fechado às 19:17" (o título de cada um sem o assunto e com a hora, se já
não tiver), volta a não lido e sobe na lista; o push sai com a mesma tag
(`grupo:<chave>`), sem tocar de novo (`renotify` falso), e leva `count`.
Não junta: crítico, com botões, com progresso, "só apagar" e aviso com
`dedup_key`. Até `MAX_ENTRIES` (20). Fala e mensageiro recebem cada um (é
informação de agora). Quem põe a chave:
- regra de aviso: `notify_rule:<id>`, janela `notify_rules.merge_s` (nulo = a
  da instalação, 0 = não junta), assunto = nome do ponto;
- ação "Avisar": só com o campo `merge` (duração) no bloco; chave = `tag:<tag>`
  ou `automation:<id>`, assunto = nome da automação;
- janela da instalação: `tenants.settings["notifications"]["merge_s"]`
  (padrão 120 s; preferências da central, `/notificacoes/preferencias`, administradores).

**Horário de silêncio**: o canal declara `quiet_scope` no plugin
(`Notifier::Channels`): `:person` (push: o de cada pessoa,
`users.dashboard_prefs["notifications"]["quiet"]`, conferido por pessoa no
`Push.deliver`) ou `:house` (fala na Echo/player e mensageiros: o da casa,
`tenants.settings["notifications"]["quiet"]`, no `Notifier.deliver_channels`).
Sem `quiet_scope` (no app) nunca cala: o aviso sempre fica no app e na web.
Janela `{enabled, from, to}` em "HH:MM" no fuso do local do aviso (ou do
primeiro local); passa da meia-noite; de = até é o dia todo. Canal novo só
declara o escopo. A ação "Falar" (fala direta, sem aviso) não passa pelo
silêncio.

**Silenciar por X horas** (por pessoa, `prefs["mutes"]` = {chave → até}):
a chave é a origem do aviso (`Notification#mute_key`: `automation:<id>` ou
`point:<id>`); silenciado = sem push para a pessoa (o aviso continua no app;
crítico ainda chega). Pela central (1, 2, 4, 8 ou 24 h), pela API e pelo
**próprio push**: `Push::Message` põe o botão `ma-mute` ("Silenciar 1 h",
tempo em `prefs["mute_hours"]`) quando há origem, o aviso não é crítico e
tem menos de 2 botões próprios; o toque vai pelo mesmo `POST /push/resposta`
com o token e silencia sem responder ao aviso (o app Android não muda: o
botão vem nos `actions` do FCM). Reativar na central ou em Configurações →
Notificações.

**Resumo diário** (`Notifications::Digest`): ligado por pessoa
(`prefs["digest"] = {enabled, at}`), o `RunSchedulesJob` manda um push só
(kind `resumo_diario`, `dedup_key` por pessoa e dia, abre
`/notificacoes/resumo`) com as últimas 24 h. Parte do resumo = plugin em
`Notifications::Digest::SECTIONS` (`describe key:, icon:` +
`lines(user, sites, range)`): aberturas (pontos com aviso/alerta que ficaram
verdadeiros ou "open" pelo histórico), alertas, comandos com falha, bateria
baixa (`devices.battery_point_id` ≤ 20%), aparelhos instáveis (quem caiu e voltou ou
reiniciou, pela contagem da Saúde dos aparelhos, `Diagnostics::Drops`), avisos e, por último, o diagnóstico com IA.
A tela mostra as mesmas partes.

**Só no resumo** (issues#120): cada pessoa escolhe onde vão os avisos
informativos (`prefs["informative"]`: `push`, o padrão, ou `digest`). Com
`digest`, aviso de nível normal dos tipos `aviso`, `automacao` e `alerta`
(`Notifications::DIGEST_KINDS`) não sai no push dela (`Notifications.digest_only?`,
conferido no `Push.deliver` junto do `hold_push?`), mas fica no app e na web.
Importante e crítico seguem com push; resumo diário, convite, sistema e
integração nunca são segurados (falha de integração não pode sumir). Fala e
mensageiros não mudam. A parte `Informative` do resumo ("Só no resumo", logo
depois da avaliação para caber no push) lista os informativos das últimas 24 h
agrupados pela origem (`mute_key`, senão o título) com a contagem ("Portão: 18
avisos"), até 10 linhas e "E mais N avisos de outras origens"; a mesma lista vai
no push do resumo, em `/notificacoes/resumo` e no `GET /notifications/digest`.
Com o resumo diário desligado, a tela de preferências mostra um aviso pedindo
para ligar.

**Diagnóstico** (issues#137, `Notifications::Digest::Diagnosis`, a última parte para não tirar fatos do corpo do
push): até 3 leituras de padrão em frases curtas, como "Canal 19 do DVR caiu 6 vezes, sempre entre 5h–9h e
13h–16h: provável sol/calor ou fonte". **Desligado por padrão**: liga em Configurações → IA
(`tenants.settings["ai"]["diagnosis_enabled"]`, só o Dono muda), com o aviso de que os fatos vão ao provedor da chave.

- **Quando**: o `DigestDiagnosisJob` (fila `slow`) roda uma vez por dia às 5:10 (America/Sao_Paulo; depois do
  `readings_maintenance` das 3h e do `firmware_check` das 4:20), percorre as instalações e os locais um por vez e
  faz **uma** chamada por local (`Ai::Request`, origem `resumo`, segundo plano, saída estruturada, limite do
  `Ai::Budget`). Guarda em `digest_diagnoses` (local + data no fuso de `Notifications.zone`, única; o job regrava o
  dia e apaga o que passou de 30 dias).
- **Fatos** (`Notifications::DailyDiagnosis::Facts`, direto do banco, só agregados de 7 dias): quedas e voltas por
  ponto (`events` `quality`) contadas por faixa de 2 h no fuso do local, em 24 h e em 7 dias; comandos `failed` e
  `skipped` por ponto; achados não silenciados da Saúde dos aparelhos (só regra, severidade e sujeito; achado de
  integração fica de fora); e do servidor só o que o `ServerVitals` guarda (temperatura atual e a última queda de
  rede ou desligamento, se foi nos 7 dias). Até 40 sujeitos, os de mais ocorrências; nomes pelo `Sensitive.scrub`.
- **Quem lê**: o resumo, a tela e `GET /api/v1/notifications/digest` só leem a leitura mais nova de cada local
  com data de **hoje ou de ontem**; mais velha não aparece. Nunca chamam a IA. Aparece para quem tem papel no local
  (`Digest.sites_for`); com mais de um local, a frase leva o nome do local na frente.
- **Quando some**: desligado, sem provedor, dia sem fato (nem chama a IA), limite estourado, local ou instalação em
  sombra, provedor sem saída estruturada, erro da IA ou resposta fora do formato (`Rails.error.report`, handled) e
  quando todas as leituras são descartadas. Leitura descartada: cita ponto ou aparelho de fora do local, `server`
  sem fato do servidor, texto vazio ou com mais de 200 caracteres.
- **Idioma**: um por instalação, o do dono mais antigo (`dashboard_prefs["locale"]`, senão o padrão), na coluna
  `locale`. A tela mostra só o `text`.

**Relatório mensal** (`Notifications::Monthly`, issues#132): o resumo do mês para o cliente final, na tela
`/notificacoes/resumo-mensal?mes=AAAA-MM` (aba "Relatório mensal" da central; sem `mes`, inválido ou no futuro, abre o
mês anterior fechado no fuso de `Notifications.zone`; o mês corrente vai "até hoje", marcado como parcial). Monta pelo
mesmo `Digest.build(user, range:, sections:)` com o intervalo do mês e as partes de
`Notifications::Monthly::SECTIONS` (mesmo molde `describe key:, icon:` + `lines(user, sites, range)`):

- **Energia**: `EnergyUse.report(site, period: "month", now: <fim do mês ou agora>)` por local (kWh, custo com
  tarifa e variação contra o mês anterior inteiro); some sem medidor. Com `now` no passado o `Dashboards::Energy`
  não usa o valor atual do ponto para a última hora.
- **Alertas**: abertos (`opened_at`) e fechados (`resolved_at`) no mês e as 3 regras mais frequentes.
- **A casa fez sozinha**: `automation_runs` `done` (sem `dry_run` nem `shadow`) e `commands` `source: automation`
  `confirmed`.
- **Falhas**: `commands` e `automation_runs` `failed` (fora simulação e sombra), por ponto/automação (4 nomes).
- **Resolvido**: alertas fechados no mês + pontos com comando `failed` no mês cujo último comando do mês foi
  `confirmed` (`DISTINCT ON` no banco).

Só os locais da pessoa (`Digest.sites_for`); com mais de um, cada linha leva o nome do local. Tudo por
contagem/agrupamento no banco. "Imprimir / salvar PDF" chama `window.print()` (Stimulus `print`); a versão impressa
usa as classes `.ss-print*` da gem e `print:hidden`/`print:block` do Tailwind (sem CSS próprio): sai sem a moldura,
abas, seletor e botões, com o cabeçalho "Relatório de <mês> · <instalação>". No app a tela vem pelo `AppScreen`
(o botão de imprimir não vem: é `type=button`).

Push: preferência `prefs["monthly"] = {enabled, at}` (desligada por padrão, `Notifications::USER_DEFAULTS`), na
tela de preferências logo abaixo do resumo diário. `Monthly.tick` no `RunSchedulesJob`: devido entre os dias 1 e 3
do mês (`SEND_DAYS`, fuso do local) depois da hora escolhida, uma vez por mês (`dedup_key
"monthly:<user_id>:<AAAA-MM do mês relatado>"`); depois do dia 3 aquele mês não vai. Kind `resumo_mensal`, no idioma
da pessoa, `data: {url: "/notificacoes/resumo-mensal?mes=AAAA-MM", tag: "resumo-mensal"}`, corpo com até 3
números (energia em R$ ou kWh, omitida sem medidor; alertas abertos; falhas). Em sombra (`Shadow::Blocked`) não sai.
Tocar no push no app abre a tela do `data.url` (`ServerScreen`), como em qualquer push com `url`.

E-mail da casa (issues#152): para o cliente do integrador que não entra no sistema. Fica em Notificações →
Preferências, seção "Relatório mensal por e-mail", só para administrador (owner/admin): ligado, hora (padrão 08:00) e
de 1 a 5 destinatários (quem recebe não precisa ser usuário), em `house_prefs["monthly_email"]` =
`{enabled, at, to, sent}`. `Notifications::MonthlyEmail` valida antes de qualquer gravação: e-mail inválido, repetido
(sem diferenciar maiúsculas), mais de 5 ou ligado sem ninguém = nada é salvo, nem as preferências da pessoa do mesmo
pedido (web: 422 com o erro embaixo do campo; API: 422 `validation_failed` com `details.monthly_email_to`). Os campos
só mudam quando `monthly_email_enabled` vem no pedido (app antigo e PATCH parcial não apagam).

- **Envio**: `Monthly.email_tick` no `RunSchedulesJob`, ao lado do `Monthly.tick`. Dias 1 a 3 (`SEND_DAYS`, fuso de
  `Notifications.zone`) depois da hora, um e-mail do mês anterior por instalação: com `tenant.with_lock` grava
  `sent = "AAAA-MM"` e só então `MonthlyReportMailer.report(tenant, "AAAA-MM", to).deliver_later`. Reinício e ticks
  seguidos não reenviam; depois do dia 3 aquele mês não vai. `Shadow.global?` = não sai nem marca. Erro numa
  instalação vai para `Rails.error.report` e não para as outras.
- **SMTP**: sem `ApplicationMailer.deliverable?` (`SMTP_ADDRESS`), a seção avisa "E-mail não configurado neste
  servidor", o "Enviar agora" fica desabilitado, os campos salvam e o tick não tenta nem marca. Falha no job do
  e-mail (montar ou SMTP) vai para `Rails.error.report` (`rescue_from` do mailer) e não reenvia sozinha.
- **Enviar agora**: `POST /notificacoes/preferencias/enviar-relatorio` (só administrador; os outros recebem 404),
  manda o mês anterior fechado (`Monthly.month_for(tenant, nil)`) aos destinatários salvos, sem marcar `sent`. Sem
  endpoint na API: o app abre a tela pelo `ServerScreen`. Na tela é um link com `data-turbo-method="post"` (não um
  botão com `form=`, que o `AppScreen` não lê e no app mandaria o PATCH das preferências).
- **Conteúdo**: assunto "Relatório de <mês> · <instalação>"; corpo com os mesmos até 3 números do push
  (`Monthly.body(sites, range)`) sobre todos os locais, no idioma do dono (owner) ativo mais antigo
  (`Monthly.house_locale`), views `monthly_report_mailer/report.<locale>.*`. Anexo `relatorio-AAAA-MM.pdf`
  (`Monthly::Pdf`, gerado só no job): cabeçalho, partes de `SECTIONS` montadas por `Monthly.build_for_house` (todos
  os locais, sem papel de usuário; `Digest.build(nil, sites:)`), nome do local em cada linha com mais de um, parte
  vazia fora. Prawn (Ruby puro, sem navegador) com a Manrope de `vendor/fonts` para os acentos; sem ícones nem emoji.
- **API**: `GET/PATCH /api/v1/notifications/preferences` traz `house.monthly_email = {enabled, at, to, deliverable}`
  só para administrador; o PATCH aceita `monthly_email_enabled`, `monthly_email_at` e `monthly_email_to` (lista ou
  texto separado por vírgula).

**Central** (`/notificacoes`, `Notifications::Filter`): filtros por tipo,
área (pelo ponto do aviso), nível e não lidas; "Marcar estas como lidas"
respeita o filtro; selo do nível e de "N avisos juntos"; menu "Silenciar".
Preferências na própria central (aba "Preferências", `/notificacoes/preferencias`; o endereço antigo
`/configuracoes/notificacoes` redireciona), fora de Configurações.

**Sino do topo** (shell-sino): `Ss::NotificationBellComponent` no slot `bell` do `Ss::AppShellComponent`
(`web/notifications/_bell`), à direita da barra de cima, no lugar do item "Notificações" do menu. Contador de não
lidos (o mesmo `unread_notifications` do `<meta name="ma-unread">`) atualizado a cada minuto por
`GET /notificacoes/contagem` (`{count}`; não há canal em tempo real de avisos) e ao abrir; o popover carrega os
últimos 8 (`GET /notificacoes/recentes`, frame lazy, recarregado ao reabrir). Abrir um aviso marca como lido e
leva ao destino (`PATCH /notificacoes/:id/lida?open=1` → `data["url"]` interno ou o aviso na central); "Marcar
todas como lidas" fica na tela (`back=1`); engrenagem = preferências; "Ver todos os avisos" = central. O
`ss-bell:change` acerta o selo do ícone da PWA. O app segue com a aba "Avisos" (nativa).

API (app): `GET /notifications?kind=&area_id=&level=&unread=` (cada aviso
com `level`, `count`, `mute_key`; `meta.filters` = opções com rótulo,
`meta.mutes`, `meta.mute_hours`), `PATCH /notifications/read` (com os mesmos
filtros), `POST /notifications/:id/mute {hours}`, `DELETE
/notifications/mutes?key=`, `GET /notifications/digest`, `GET|PATCH
/notifications/preferences`. O app desenha os filtros e o "Silenciar" na
aba Avisos e abre o resumo e as preferências pelas telas do servidor.

Specs: `spec/services/notificacoes_menos_ruido_spec.rb` (transporte e canal
falsos, nada sai para fora) e `spec/requests/notificacoes_central_spec.rb`.

## PWA e Web Push

- Manifesto `/manifest.json`, service worker `/service-worker.js`
  (`app/views/pwa/`), ícones em `public/` (`icon-192`, `icon-512`,
  `apple-touch-icon`, `badge-96`).
- Chaves VAPID: `bin/vapid-keys [.env]` gera o par P-256 e grava só se não
  existir (a privada nunca aparece). No servidor da casa, o `bin/deploy-local` roda isso
  no servidor. Na VPS: `PREFIX=MINHA_AUTOMACAO_ bin/vapid-keys
  /opt/minha-automacao/.env` (o compose passa `VAPID_PUBLIC_KEY` e
  `VAPID_PRIVATE_KEY`). Sem as chaves, o transporte Web Push fica desligado.
  Trocar as chaves invalida as inscrições.
- **Exige https.** No servidor da casa vale pelo acesso externo
  (`https://casa-automacao.minhasuite.com`); pelo `http://192.168.68.199` o
  navegador não registra o service worker e a tela avisa.
- **Android (Chrome):** instale a PWA (menu → "Instalar app") e inscreva em
  Configurações → Meus aparelhos. Funciona também no Chrome sem instalar.
- **iPhone:** só iOS 16.4+ e só com a PWA na tela inicial (Compartilhar →
  Adicionar à Tela de Início), aberta pelo ícone. Instalar, selo do ícone, página sem conexão,
  área segura, câmeras, voz e sessão no iPhone: `docs/pwa.md`.
- "Apagar aviso" pelo Web Push fecha a notificação; alguns navegadores podem
  mostrar um aviso genérico quando um push chega sem notificação nova.
