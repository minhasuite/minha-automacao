# Câmeras

Toda câmera é um aparelho `go2rtc` com um ponto `stream` por vídeo (perfil
ou canal). O vídeo nunca vai direto do navegador para a câmera: o
`Go2rtcSyncJob` (a cada minuto) põe um stream por ponto no go2rtc do
servidor (nome = id do ponto) e a tela pede ao Rails o quadro
(`GET /cameras/:id/quadro`) e o ao vivo por WebRTC
(`POST /cameras/:id/ao-vivo`), com o papel no local. Sem `GO2RTC_URL` (VPS)
o widget mostra "Sem conexão". Câmera de nuvem ou caída não segura a tela: o
quadro vem em segundo plano e a resposta sai na hora (último quadro ou 503);
`?w=` pede um quadro menor (`docs/desempenho.md`).

## De onde vem a câmera (plugins de integração)

| Plugin | Para quê | Aparelho |
| --- | --- | --- |
| `CameraPlugin` "Câmera RTSP / ONVIF" | qualquer câmera IP | um `go2rtc`; RTSP = um ponto; ONVIF = um ponto por perfil + `motion` se houver eventos |
| `TapoPlugin` "Câmera Tapo (TP-Link)" | câmera Tapo da rede (ONVIF na 2020) | um `go2rtc` como o do ONVIF + recursos do modelo (`tapo.yml`) e, opcional, controles pela API local |
| `HikvisionPlugin` "Câmeras / DVR" | DVR/NVR Hikvision pela ISAPI | um `go2rtc` com um ponto por canal (substream) |
| `TuyaPlugin` (Smart Life) | câmera Tuya (categoria `sp`) | `tuya_local` com os dps do mapa: movimento, sirene, holofote, privacidade |

Tipo novo de câmera = plugin de integração cujo inventário devolve uma
entrada `kind: "go2rtc"` (spec "plugins falsos" em `spec/services/lote3_spec.rb`).

## Endereço do aparelho e do ponto

- Aparelho: `address` {scheme (`rtsp` padrão, `rtsps`), host, port (554),
  username, onvif_port}; `credential` = senha (cifrada). A URL RTSP com
  senha só existe na hora de falar com o go2rtc (`Drivers::Go2rtc.source`),
  nunca no banco, em log ou na tela.
- Ponto `stream`: `address` {path (caminho + consulta), port? (quando o
  perfil usa outra porta)}.
- Ponto `motion` ONVIF: `address` {onvif: "motion"}.

Prefira o substream (perfil menor) e RTSP sobre TCP (padrão do go2rtc).
Usuário sem senha fica fora do go2rtc (DVR bloqueia o usuário com senha
errada).

## Movimento

- **ONVIF** (`Onvif::Listener`, no worker; `ONVIF_LISTENER=off` desliga):
  uma thread por câmera com ponto `motion` ONVIF. Assina por
  `CreatePullPointSubscription`, pede mensagens em espera longa (20 s),
  renova a cada 5 min e lê o tópico com "motion" e o item `IsMotion`,
  `State` ou `Motion`. Caiu: o ponto fica `unavailable` e tenta de novo
  (até 60 s). WS-Security com digest e o relógio acertado pelo da câmera.
- **Tuya** (dados em `config/device_maps/tuya.yml`): o dp
  `initiative_message` (base64 de JSON) com `cmd: ipc_motion` liga o ponto
  "Movimento", que volta a falso 30 s depois do último aviso
  (`hold_s`, `PointHoldJob`). Só conta quando a câmera empurra o dp
  (`push_only`): precisa do ouvinte Tuya (`devices.listen`) ligado no
  aparelho. A câmera Tuya não fica no LocalTuya do HA, então ligar o
  ouvinte nela não briga com o HA.

## Sirene e holofote

Pontos `onoff` comuns. A sirene nasce com risco **crítico** (o mapa diz
`risk: critical`): comando só para morador ou acima e, na Alexa, só com a
confirmação de risco. Nunca acione sirene de teste.

## Snapshot no aviso e na IA

A ação "Avisar" (`camera`) e "Pedir à IA" (`cameras`) tiram o quadro por um ponto só,
`Cameras::Still.fetch(point)` (issues#140), nesta ordem:

1. o plugin da integração (`Integrations.snapshot`: Frigate, Reolink, UniFi Protect…);
2. o **snapshot HTTP do DVR/NVR**, quando o perfil do fabricante em `config/device_maps/dvr.yml` tem
   `snapshot` (Dahua/Intelbras: `/cgi-bin/snapshot.cgi?channel={channel}`; Hikvision:
   `/ISAPI/Streaming/channels/{channel}01/picture`). O perfil e o canal saem do `Cameras::Playback`
   (`address.playback: "off"` também desliga o snapshot), a porta do `http_port` do perfil ou do
   `address.http_port`, e o pedido vai pelo `Cameras::Http` (Digest). É um JPEG por pedido, **sem abrir RTSP**.
   Grava em `tmp/snapshots/<id>.jpg` e respeita o `SNAPSHOT_TTL` (3 s), como o go2rtc;
3. o go2rtc (`/api/frame.jpeg`, que abre o RTSP do canal), como antes.

`address.snapshot: "off"` no aparelho força o go2rtc. Qualquer falha (fora do ar, resposta que não é JPEG,
mais de 8 s) cai no go2rtc. **Senha errada (401)** põe o aparelho 15 min numa espera no cache, sem novo pedido
ao DVR (o DVR bloqueia o usuário com senha errada), e o quadro vem do go2rtc. A senha só vai no Digest: nunca
no log, na mensagem de erro nem numa URL. Câmera avulsa RTSP/ONVIF sem perfil segue pelo go2rtc.
A tela (quadro e ao vivo) não passa por aqui: segue no `Drivers::Go2rtc.frame`.

## PTZ, gravação e falar (ondaC2)

Na página do ponto de vídeo (`/pontos/:id`) e no app (câmera em tela cheia):

- **PTZ**: comando `ptz` no ponto `stream` (`left`, `right`, `up`, `down`,
  `zoom_in`, `zoom_out`, `home` ou `preset:<token>`), pelo ONVIF da câmera
  (`ContinuousMove` de 1 s com Timeout, `GotoHomePosition`, `GotoPreset`;
  `Drivers::Camera`). A descoberta ONVIF marca `ptz` quando a câmera tem o
  serviço; dá para ligar à mão em "Ajustes da câmera".
- **Gravação própria** (`Recordings`): `address.record` {mode `off` |
  `continuous` | `events`, `retention_days`, `event_s`}. O go2rtc entrega o
  MP4 (`/api/stream.mp4?duration=`) e o arquivo fica em
  `RECORDINGS_DIR/<local>/<ponto>/<dia>/` (padrão `storage/recordings`), com
  o índice em `camera_recordings`. Contínua: `Recordings::Recorder` no worker
  (trechos de 60 s; `RECORDINGS=off` desliga). Por evento: um ponto `motion`
  do mesmo aparelho ligando grava `event_s`. Na hora: comando `record`
  (segundos). Retenção: `RecordingsPurgeJob` a cada hora. As gravações
  aparecem em Mídia → Gravações das câmeras (ver, ou mandar para a TV).
- **Falar (áudio de duas vias)**: "Tem alto-falante" liga `play_media` no
  ponto. Na web, "Falar" refaz o ao vivo WebRTC mandando o microfone (o
  go2rtc repassa pelo backchannel da câmera). No app, segura e fala: o áudio
  vai por `POST /api/v1/points/:id/talk` e o go2rtc toca
  (`POST /api/streams?dst=<ponto>&src=ffmpeg:<url>`). A câmera também vira
  canal de fala (ação "Falar", avisos).

## Câmeras Tapo (TP-Link)

Plugin `TapoPlugin` (`< LanPlugin`, uma integração por câmera). Por baixo é
o mesmo caminho das câmeras ONVIF: `Onvif.inventory` na porta **2020** com a
**conta da câmera**, aparelho `go2rtc`, um ponto `stream` por perfil
(`/stream1` = "Vídeo (alta)", `/stream2` = "Vídeo (baixa)"), movimento e
outros eventos pelo `Onvif::Listener` e PTZ pelo `Drivers::Camera`. O que é
da Tapo:

- **Recursos por modelo** em `config/device_maps/tapo.yml` (`Tapo.preset`,
  prefixo mais longo do modelo que o ONVIF informa): `ptz`, `siren`,
  `two_way_audio`, `spotlight`, `rtsp` e `streams` extras (lente tele da
  C246D/C840 em `/stream6` e `/stream7`). Viram `address.supports` dos
  pontos de vídeo e `address.features` do aparelho. Modelo novo = linha no
  YAML. Modelo com `rtsp: false` (bateria C4xx, campainha D230, o que fica
  atrás do hub H200) é recusado com o aviso.
- **Falar** (senha da nuvem preenchida e modelo com `two_way_audio`): o
  vídeo principal ganha `address.talk` e o comando `play_media`; o
  `Go2rtcSyncJob` põe o stream com duas fontes, o RTSP e o
  `tapo://<senha da nuvem>@IP` (o PUT do go2rtc 1.9.9 aceita `src` repetido;
  `Plugin.extra_sources(point)`). O vídeo continua vindo do RTSP; o `tapo://`
  dá o áudio de volta (o ONVIF da Tapo é só Profile S, sem áudio de volta;
  codec PCMA/8000, o mesmo do `play_audio`).
- **Controle pela API local** (`Tapo::Client`, opcional): HTTPS 443 da
  câmera, usuário `admin` + senha da nuvem, no formato do pytapo (o mesmo
  do `tapo_control` do HA). Login seguro (`encrypt_type` 3: cnonce →
  nonce + `device_confirm`, `digest_passwd`, pedidos AES-CBC em
  `securePassthrough` com `Seq`/`Tapo_tag`) ou o antigo (MD5, às claras).
  Pontos `onoff` com `address.tapo` (tipos em `controls` do `tapo.yml`):
  **Modo privacidade** (`setLensMaskConfig`), **LED de status**
  (`setLedStatus`), **Detecção de movimento** (`setDetectionConfig`) e
  **Sirene** (alarme manual `do`/`manual_msg_alarm`, risco **crítico**; só nas
  famílias com `siren`). Entram só com as três chaves: senha da nuvem, caixa
  "Controlar pela API local" e o `FeatureFlag` `tapo_control` (interruptor
  geral; desligado, a varredura não cria os pontos e o comando recusa).
  Comando e leitura passam pelo plugin (`camera_command`/`camera_poll`,
  chamados pelo `Drivers::Camera` para ponto que não é vídeo); o aparelho
  nasce com leitura a cada 5 min (`go2rtc` está no `Polling::DEVICES`; câmera
  sem controle não lê nada). Leitura que falha deixa só os controles
  indisponíveis (vídeo e movimento seguem com go2rtc e ONVIF). Ligar o
  controle depois (Reconfigurar) põe os pontos no aparelho já adotado na
  próxima varredura (`Integrations::IDENTITY` inclui `tapo`).
- **Procurar na rede**: pelo nome que a câmera pede ao roteador (DHCP
  `c200_xxxx`, `tc70_xxxx`, `d230_xxxx`, os mesmos do manifesto do
  `tapo_control`); só lista e preenche o IP.

### Passo a passo (dono)

1. **IP fixo**: no roteador, reserve um IP para a câmera (DHCP estático pelo
   MAC). Sem isso o go2rtc perde a câmera quando o IP muda.
2. **Conta da câmera**: no app Tapo, abra a câmera → engrenagem →
   **Configurações avançadas → Conta da câmera** e crie usuário e senha
   (só letras e números evitam problema no RTSP). É a conta do RTSP e do
   ONVIF, diferente da conta TP-Link.
3. (Opcional, para falar e controlar) **Senha da nuvem** = a senha da conta
   TP-Link do app. Em firmware de 2024 em diante, ligue no app **Eu → Tapo
   Lab → Compatibilidade com terceiros** (sem ela a câmera recusa o login
   local e o MA mostra esse aviso).
4. No MA: **Integrações → Câmera Tapo (TP-Link)** → IP (ou "Procurar na
   rede"), porta **2020**, usuário e senha da conta da câmera; senha da nuvem
   e "Controlar pela API local" se quiser → Continuar → marque a câmera →
   **Adicionar**.
5. A Tapo aceita só duas destas três ao mesmo tempo: Tapo Care, gravação no
   cartão e NVR/ONVIF (o MA conta como NVR). Se o vídeo não abrir, desligue
   uma das outras.

### Limites e o que falta conferir com a câmera de verdade

Tudo foi conferido só com WebMock (ONVIF e uma câmera de mentira que faz o
login seguro). Falta ver numa Tapo real: o tópico do movimento no PullPoint
(`CellMotionDetector`, esperado), PTZ pelo ONVIF da 2020, a fonte `tapo://`
com a senha da nuvem em firmware novo (o go2rtc pode pedir
`admin:<SHA-256 em maiúsculas>`), o login local com "Compatibilidade com
terceiros" ligada e a duração da sirene (o ponto fica ligado até "desligar";
a câmera para sozinha no tempo do app). Firmware que só fala o login novo
(TPAP/SPAKE2+) não é suportado: a mensagem pede a "Compatibilidade com
terceiros". Holofote (`spotlight`) só está declarado no mapa, sem comando.
Câmera de bateria e atrás do hub H200 não têm RTSP/ONVIF: ficam de fora.

## Tela de Câmeras, ao vivo fora de casa e gravações do DVR (cameras2)

### Ao vivo fora de casa

O WebRTC entrega a mídia pela porta 8555 do servidor, anunciada em `APP_HOST`:
só a rede de casa chega nela. Pelo acesso externo (`casa-automacao.minhasuite.com`,
túnel HTTP reverso) a oferta SDP passa, mas o vídeo não. Por isso há dois
caminhos que passam pelo próprio Rails:

- **MSE por WebSocket** (web): `GET /cameras/:id/mse` com `Upgrade: websocket`.
  O controller confere sessão, papel no local (qualquer papel, como o
  `/quadro`), origem (`Origin` = o host do pedido: outro site não abre o
  WebSocket com o cookie) e a vaga do limite; toma a conexão do Puma (Rack
  hijack: a thread do Puma volta na hora) e o `Cameras::WsProxy` abre
  `/api/ws?src=<stream>` no go2rtc com a mesma `Sec-WebSocket-Key` do navegador
  (o 101 do go2rtc vale para ele) e só copia bytes, numa thread própria. Nada de
  Action Cable. Túnel: o vídeo não para de passar; conexão sem byte por 30 s
  fecha, e nenhuma passa de 30 min (o navegador abre de novo sozinho).
- **HLS** (app e Safari sem MSE): `GET /cameras/:id/hls` (web, sessão) ou
  `GET /api/v1/cameras/:id/hls` (app) devolvem um caminho assinado
  `/cameras/:id/hls/<token>/stream.m3u8` (`Cameras::HlsToken`: ponto, pessoa e
  stream; 6 h). O player não leva sessão nem cabeçalho; os endereços relativos do
  go2rtc (`hls/playlist.m3u8?id=…`, `init.mp4`, `segment.m4s`) caem embaixo do
  token. O índice principal confere de novo a pessoa e o papel, ocupa uma vaga e
  prende a sessão HLS do go2rtc ao token (cache); os pedaços só passam com essa
  sessão. HLS fMP4 só de vídeo (`mp4=`), pedidos curtos (bom para o túnel).
- **Limite por pessoa** (`Cameras::Streams`): `CAMERA_STREAMS_PER_USER`
  (padrão 8) vídeos pelo proxy ao mesmo tempo; vaga renovada enquanto o vídeo
  passa e solta ao fechar ou 45 s sem uso. Excedente: 429 (o card fica na foto).
  Fica no cache (Solid Cache: vale para os processos do Puma).

**Cliente web** (`camera_controller.js`): tenta WebRTC; sem vídeo em 4 s cai para
o MSE pelo proxy (protocolo do `video-rtc.js` do go2rtc: manda os codecs, recebe
`{type: "mse"}`, junta os pedaços num `SourceBuffer` perto do vivo); sem MSE
(`MediaSource`/`ManagedMediaSource`), o HLS nativo. Depois de um WebRTC que não
conectou, a página vai direto ao MSE por 5 min (as outras câmeras não esperam).
"Falar" precisa do WebRTC (o microfone vai por ele): fora de casa avisa
("só na rede de casa") e segue com o vídeo; no app o falar é o `POST /talk`, que
funciona de qualquer lugar.

**App** (`LiveCamera`): mesma ordem; o fallback é o HLS tocado pelo
`video_player` (ExoPlayer/AVPlayer tocam HLS sem nada a mais, não há MSE no app e
o WebSocket+MSE exigiria um player próprio). Escolhido por ser o caminho mais
simples e seguro: só HTTP curto pelo túnel, link assinado, sem cabeçalho.

**Caminho pela rede no app (mobile-ajustes, 15/11/2026; `livePathProvider`)**: o app já sabe se está na
rede de casa (endereço de casa cadastrado e respondendo ao `/up` em 1,5 s) e decide antes de tentar:

| Onde | Antes | Agora |
|---|---|---|
| Em casa (endereço de casa em uso) | WebRTC com STUN (coleta de candidatos esperava o STUN, até 2 s); depois de uma queda fora de casa, 5 min indo ao HLS mesmo em casa | WebRTC só com candidatos locais (coleta em milissegundos), sem o "pular 5 min" |
| Fora (endereço de casa cadastrado e sem resposta) | coleta (até 2 s) + troca do SDP pelo túnel + 4 s esperando mídia que nunca chega + pedir o link do HLS + HLS | HLS direto |
| Sem endereço de casa cadastrado | igual ao "fora" de antes | WebRTC como antes, com o link do HLS já pedido em paralelo (a queda toca na hora) |

Medido (go2rtc 1.9.9 em container com fonte de teste `ffmpeg:virtual?video=testsrc…#video=h264` re-servida por
RTSP como uma câmera, e o Rails de dev com `GO2RTC_URL` apontando para ele): link assinado
(`GET /api/v1/cameras/:id/hls`) 0,02–0,1 s; índice pelo Rails 0,1–0,2 s; `init.mp4` + 1º pedaço 0,19–0,28 s
(go2rtc direto: 0,12 s). O servidor não é o gargalo: pedaços de 0,5 s (`TARGETDURATION:1`) e o pedaço
bloqueia até haver vídeo. O que pesava era o app: fora de casa ~6–7 s parados antes de começar o HLS (até 2 s
de coleta + SDP + 4 s), que agora somem; sobra o túnel e o buffer inicial do ExoPlayer (~2,5 s de mídia,
`bufferForPlaybackMs` padrão; o `video_player` não deixa mudar). Ganho esperado fora de casa: de ~8–10 s para
~3–4 s até o 1º quadro em movimento (a foto do card aparece na hora, como antes). Câmera real (DVR) soma o
tempo de abrir o RTSP (~0,5–1,5 s) nos dois casos.

### Gravações do DVR (linha do tempo e reprodução)

Perfil por fabricante como **dado** em `config/device_maps/dvr.yml`
(`Cameras::Playback`): como achar o perfil (`match` no caminho do ponto,
`manufacturers`, ou `address.playback` do aparelho = chave/`off`), o canal
(regex), o caminho RTSP da reprodução (`{channel}`, `{start}`, `{end}` com
`time_format`), `source_suffix` (`#backchannel=0`), `window_s`, a porta HTTP e o
`finder` que lista as gravações. Hoje: Dahua/Intelbras
(`/cam/playback?channel=N&starttime=AAAA_MM_DD_HH_MM_SS&endtime=…`) e Hikvision
(`/Streaming/tracks/N01?starttime=…Z`). Hora = hora local do DVR = fuso do local.

**Aberto/fechado**: fabricante novo = bloco no YAML; se ele lista gravações de
outro jeito, módulo com `find(http, canal, de, até)` em
`Cameras::Timeline::FINDERS` (hoje `dahua_cgi` = `mediaFileFind.cgi`
factory.create → findFile → findNextFile em páginas → close/destroy; `isapi` =
`POST /ISAPI/ContentMgmt/search` em páginas enquanto vier `MORE`). Digest MD5 ou
SHA-256 (`Cameras::Http`, reaproveita o `Isapi.digest`). Nome do evento do DVR →
tipo (motion, person, vehicle, line, region, alarm) no `events` do perfil.

- **Linha do tempo** (`Cameras::Timeline.for(ponto, dia)`): trechos gravados
  (arquivos emendados) e os de evento, com o rótulo traduzido. Cache 2 min (hoje)
  ou 1 h (dias passados); até 90 dias. Erro do DVR (senha, fora do ar) vira
  `error` na resposta, nunca exceção. Web: `GET /cameras/:id/linha-do-tempo`
  (quadro ou `.json`); app: `GET /api/v1/cameras/:id/timeline?day=`.
- **Reprodução** sob demanda, como o `on_demand`: `POST /cameras/:id/reproduzir`
  (`inicio`, `troca`) / `POST /api/v1/cameras/:id/playback` (`start`,
  `replace`) põem no go2rtc o stream `pb_<hex>` com a fonte do perfil e o dono
  (ponto + pessoa) no cache por 2 min, renovado enquanto alguém assiste;
  `DELETE` para; o `Go2rtcSyncJob` tira os `pb_` sem dono. A reprodução toca pelos
  mesmos caminhos do ao vivo com `?pb=` (WebRTC, MSE) ou pelo HLS assinado;
  `?pb=` de outra pessoa ou de outra câmera = 404. Pular ±30 s = nova reprodução
  a partir da posição (início + tempo tocando); velocidade só 1x.

### Tela de Câmeras

- **Web**: menu "Câmeras" (`/cameras`, aparece com alguma câmera visível; local
  pela troca de local da moldura): grade com o ao vivo automático do card
  (`autoplay`, `CameraWidget::AUTOPLAY_MAX`), setas entre os cards e Enter abre.
  `/cameras/:id`: a câmera grande com ← → / PageUp/PageDown / arrastar para
  trocar, F ou o botão para tela cheia, Falar onde o ponto tem `play_media` (e
  quem vê pode comandar), e a linha do tempo (`Ss::StateBandsComponent`; tocar
  na faixa, num evento ou no campo de hora toca dali; ±30 s; voltar ao vivo).
  Controllers `camera-nav` e `camera-playback`.
- **App**: Mais → Câmeras (`/mais/cameras`, `CamerasScreen`): a grade com
  `AutoplayCamera`; tocar abre `CameraViewerScreen` (arrastar troca de câmera,
  tela cheia deitada, `CameraControls` para falar/mover/gravar) e
  `CameraTimelineScreen` (`SsStateBands`, eventos, horário, ±30 s, ao vivo).
  Lista: `GET /api/v1/sites/:id/cameras` (com `features`: live, talk, ptz,
  playback, resolvidos no servidor).

### Limites e o que falta conferir com o DVR de verdade

Tudo conferido só com go2rtc e DVR falsos (WebMock e socket local). Falta ver no
MHDX 3216: o formato exato do `findNextFile` (o `Channel` da resposta é 0-based; o
pedido usa o canal do caminho, 1-based), se o `findFile` sem gravação volta 400
nesse firmware, o tempo de abertura do `cam/playback` no go2rtc 1.9.9 e se o túnel
(`ms-tunel-casa`) repassa o `Upgrade: websocket` (o Action Cable já passa por ele).
Sem áudio no HLS (só vídeo). DVR com relógio fora do fuso do local desloca a
linha do tempo.

## Câmeras pré-carregadas e quadro na hora (mobile-ajustes, 15/11/2026)

- **`Cameras::Warmer`** (worker) é **opcional** desde 06/12/2026 (issues#140): vem desligada e só sobe com
  `CAMERA_PRELOAD=on` (`Cameras::Warmer.enabled?`; sem a variável ou com `off`, desligada). Ganho: o primeiro
  quadro das câmeras lentas cai de ~4 s para ~1 s. Custo: **um RTSP aberto por câmera no DVR o tempo todo**,
  mesmo sem ninguém olhando (na casa, o DVR reiniciava pelo watchdog e o servidor esquentava). Ligada, uma thread por câmera da rede de casa
  (sem `on_demand`, sem MQTT, com fonte) segura um consumidor no go2rtc (`/api/stream.mp4`, lido e
  descartado), e o RTSP com o DVR fica aberto. Medido na casa: o primeiro quadro das câmeras lentas
  (canais 17 a 19) caiu de ~4,2 s para ~1 s; custo ~100 kbps por câmera dentro do compose. A lista é
  refeita a cada 60 s; câmera que cai tenta de novo com espera crescente (até 2 min). O go2rtc 1.9.9
  não tem `preload` pela API (a imagem `1.9.10` publicada ainda é a mesma revisão).
- **Quadro na hora** (`Drivers::Go2rtc.frame`): com um quadro guardado de até `QUICK_MAX` (30 s), ele sai
  na hora com a idade ("há 12 s") e o novo vem em segundo plano; sem quadro recente, busca na hora como
  antes. Vale para a web e o app (mesmo endpoint).
- O esqueleto de carregando já é do `Ss::CameraTileComponent`/`SsCameraTile` (estado `loading`) e só
  aparece até o primeiro quadro.


## Sob demanda: quem abre RTSP no DVR (issues#140, 06/12/2026)

Regra: o go2rtc só abre o RTSP de um canal quando há consumidor, e o MA só põe consumidor quando há pessoa
olhando, automação pedindo ou gravação configurada. Cada caminho que toca o go2rtc:

| Caminho | Abre RTSP quando | User-Agent no go2rtc |
|---|---|---|
| `Cameras::Warmer` (worker) | só com `CAMERA_PRELOAD=on`: um por câmera da rede de casa, o tempo todo | `MA-Warmer` |
| `Recordings::Recorder` (worker) | só ponto com gravação `continuous` | `MA-Recorder` |
| `CameraRecordJob` (gravação por evento ou comando `record`) | movimento em câmera com gravação `events`, ou comando pedido | `MA-Recorder` |
| Quadro da tela (`Drivers::Go2rtc.frame`/`fetch_later`) | alguém com a tela aberta: o card pede quadro só na tela e com a aba visível | `MA-Frame` |
| Quadro da IA e do aviso (`Cameras::Still`) | automação rodando; pelo snapshot HTTP do DVR quando há perfil (sem RTSP), senão go2rtc | `MA-Frame` |
| Ao vivo WebRTC, MSE e HLS | pessoa assistindo; a web fecha fora da tela e com a aba escondida | `MA-Live` |
| Reprodução `pb_…` | pessoa assistindo; o dono fica no cache por 120 s e o `sync!` tira o stream sem dono | `MA-Live` |
| `play_audio` (comando `play_media`) | o comando, enquanto toca | `MA` |
| `Go2rtcSyncJob` (`sync!`, a cada minuto) | nunca: só cadastra e tira streams (`PUT`/`DELETE /api/streams`), sem consumir | `MA` |

Fora do go2rtc e sem RTSP: `DvrEvents::Listener` (uma conexão HTTP de eventos por DVR com `address.events`) e
`Onvif::Listener` (assinatura de eventos ONVIF). A spec `spec/services/cameras_sob_demanda_spec.rb` confere que,
com câmeras cadastradas, sem gravação contínua e sem `CAMERA_PRELOAD`, nada sai para `/api/stream.mp4` nem
`/api/frame.jpeg`.

**Medir a carga** (`Cameras::Load`, lê `GET /api/streams`): no go2rtc 1.9.9 o produtor parado é só `{"url"}`, e
com a conexão aberta vira a conexão inteira (`id`, `format_name`, `remote_addr`…); o consumidor traz o
`user_agent` da tabela acima (o que não é do MA conta como pessoa).
- **Saúde → Câmeras e DVR** (só administradores): conexões abertas agora, por aparelho, e quem consome (pessoa ao
  vivo, gravação, pré-carga, quadro). Stream com produtor e sem consumidor em leituras com 5 min ou mais de
  distância fica em atenção. go2rtc fora do ar vira item de erro; sem `GO2RTC_URL` ou sem câmera, nada.
- **Sistema** (pontos com histórico, por local): "Conexões abertas com câmeras" (`camera_producers`) e "Conexões
  com câmeras sem consumidor" (`camera_producers_idle`), para cruzar com os reinícios do DVR. Sem go2rtc, sem ponto.
- **Resumo do integrador**: os mesmos dois totais do servidor no bloco `house` (só números).

## Movimento do DVR/NVR em tempo real (`DvrEvents`, 23/11/2026)

O gravador avisa quando um canal vê movimento e o MA acende o ponto "Movimento · <câmera>" (e apaga no fim), sem IA
e sem custo. No Intelbras/Dahua com a "detecção inteligente" (SMD) ligada, o DVR só avisa pessoa ou veículo
(árvore, sombra e bicho não) e diz qual dos dois (issues#134): o MA acende também "Pessoa · <câmera>"
(SmartMotionHuman) e "Veículo · <câmera>" (SmartMotionVehicle).

- **Movimento** segue juntando os três códigos (VideoMotion, SmartMotionHuman e SmartMotionVehicle): liga no Start
  de qualquer um e só apaga quando todos os que começaram naquele canal pararam. Automação que já usa o Movimento
  continua igual (mesmo ponto, mesmo id).
- **Pessoa** e **Veículo** ligam e apagam só pelo próprio código. Dependem do **SMD ligado por canal no DVR**
  (Intelbras: Configurações → Eventos → Detecção inteligente, canal a canal); sem isso o DVR só manda VideoMotion e
  os dois nunca acendem.
- Exemplo (a calçada da casa): gatilho "Pessoa · Calçada" ligou → "Pedir à IA" com a câmera da calçada e o
  "Pular se o quadro for quase igual ao último enviado" ligado (`docs/ia.md`). Carro passando não acende a Pessoa, e
  a pessoa parada no mesmo lugar não gasta uma chamada a cada aviso.

- Liga por aparelho: `address.events` = protocolo de `DvrEvents::PROTOCOLS` no aparelho `go2rtc` do DVR (hoje
  `dahua`, que vale para Intelbras e Dahua: `eventManager.cgi?action=attach`, Digest pelo `Isapi.digest`).
- Pontos: por ponto `stream` com canal no caminho RTSP (`channel=N`), três `motion` (device_class `motion`) na área
  da câmera, `address` {dvr_event: "motion"|"person"|"vehicle", channel: N} (`DvrEvents.ensure_points!`,
  idempotente, a cada conexão; o que já existe fica com o mesmo id).
- Ouvinte no worker (`DvrEvents::Listener`, `DVR_EVENTS=off` desliga): uma thread por aparelho, batimento de 20 s,
  o estado de quem está ativo por canal no `DvrEvents::Tracker` (por conexão), caiu = os três pontos de cada canal
  indisponíveis, nova tentativa com espera crescente até 60 s.
- Protocolo novo (Hikvision ISAPI, ...) = módulo com `path`, `parse(texto)` → [[tipo, canal, ligado]] (tipo
  "motion", "person" ou "vehicle") e
  `channel(ponto)` + chave em `PROTOCOLS`.

## Log do DVR: por que ele reiniciou (`DvrLogs`, issues#148, 06/12/2026)

A Saúde dos aparelhos (issues#123) avisa que o DVR caiu, voltou ou reiniciou várias vezes; o **motivo**
(queda de energia, reinício agendado, pelo usuário, travamento, atualização) fica no log do gravador, que só a
conta de administrador lê. O MA continua usando a conta limitada no vídeo e nos eventos.

- **Conta só para o log**: no aparelho `go2rtc` com `address.events` em `DvrEvents::PROTOCOLS` (hoje `dahua`),
  Editar → "Conta do log (opcional)". Usuário em `address.log_username` (em `Sensitive::KEYS`: oculto para quem
  não é técnico nem dono), senha em `devices.log_credential` (`encrypts`, coluna própria; **não** a
  `credential`, que segue sendo a conta limitada). Usuário ou senha vazios = leitura desligada. A senha nunca vai
  para o HTML (o campo mostra "Senha definida." e "Trocar a senha"; em branco mantém), o `DeviceSerializer`, o
  `Accounts::ExportData`, o log nem o trace. Só técnico+ edita (como o resto do aparelho).
- **Leitor por fabricante (aberto/fechado)**: `DvrLogs::READERS = { "dahua" => DvrLogs::Dahua }`, escolhido pela
  mesma chave de `address.events`. Fabricante novo = módulo com `read(http, de, até)` → `[{"at", "type"}]` +
  chave no registro, sem `case`. O Dahua/Intelbras: `/cgi-bin/log.cgi?action=startFind` (StartTime/EndTime na
  hora local do DVR = fuso do local) → `doSeekFind` em páginas (`PAGE` 100, `MAX_PAGES` 20) → `stopFind`
  sempre no `ensure`. Digest pelo `Isapi.digest` (`DvrLogs::Http`, um pedido com senha, sem insistir), 10 s de
  conexão e de leitura por pedido. Só leitura: nada de apagar log nem mudar configuração.
- **De-para em dado**: bloco `log_reasons` do perfil em `config/device_maps/dvr.yml` (`boot`, `reasons`,
  `unknown`, `pair_s`; `DvrLogs::Reasons`). O tipo em `reasons` vira o motivo (`power`, `scheduled`, `user`,
  `crash`, `upgrade`) e o boot que vem até `pair_s` depois é o mesmo reinício; boot sem desligamento registrado
  antes = "Provável queda de energia"; tipo que casa com `unknown` e não está no mapa = "Desconhecido", com o
  código bruto à vista do técnico/dono na página para ajustar o YAML. Os nomes vêm do protocolo HTTP da Dahua e
  **ainda não foram conferidos no MHDX 3216 da casa**: o ajuste é só no YAML.
- **Guardado no aparelho** (`devices.log_state`, jsonb): os 20 últimos reinícios (sem repetir hora + código), o
  estado da última leitura (`last`: hora, `ok`/`auth`/`offline`/`invalid`, quantos achou), `read_at`,
  `queued_at` e `paused_until`. A página lê só daqui, nunca do DVR.
- **Limite**: uma leitura por aparelho a cada 5 min (`EVERY`), contando o "Ler agora", o pedido na fila e o
  gatilho da Saúde. Depois de um 401, pausa de 1 h (`PAUSE`) ou até alguém trocar o usuário ou a senha do log
  (o DVR bloqueia a conta depois de algumas senhas erradas). 401, tempo esgotado, recusa de conexão, DVR fora e
  resposta fora do formato viram o estado da leitura: sem exceção solta e sem nova tentativa automática.
- **Quem lê**: o `DvrLogReadJob` (fila normal), posto pelo "Ler agora" (técnico+, janela de 7 dias) e pela volta
  do DVR (`DvrEvents.restore`, janela do último sinal bom até agora, no máximo 24 h); e o aviso da Saúde
  (`DvrLogs.await`, abaixo). Nunca no request da página.
- **Aviso e achado da Saúde**: `Diagnostics.notify!`, só para o aviso que ainda não saiu na semana, chama
  `Rebooted.notice_detail` (vale para "Reiniciou" e "Cai e volta"): lê a janela (no máximo 24 h) numa thread e
  espera no máximo 15 s (`WAIT`). Terminou bem: o texto ganha "· última: queda de energia às 03:12". Sem conta,
  falha, limite sem leitura boa ou demora: o aviso sai igual ao da parte 1 (a leitura que demorou termina
  sozinha). O achado da Saúde mostra o último motivo guardado ("último reinício no log do DVR: ... em ...").
- **Página do aparelho** (`/dispositivos/:id`, seção "Reinícios do DVR", `web/devices/_dvr_log`; o app vê pelo
  AppScreen): sem conta (convite com link para Editar só para técnico+; os outros veem "Leitura do log
  desligada."), lendo, nunca lido, nada encontrado, lista (data, hora e motivo) e erro com a causa ("Senha
  recusada", "Sem resposta", "Resposta fora do formato"); botão "Ler agora" (técnico+).
- Specs: `spec/services/dvr_logs_spec.rb` (leitor, de-para, limites, falhas, aviso) e
  `spec/requests/dvr_logs_spec.rb` (página nos papéis, senha que não vaza, AppScreen com `APPWEB_DUMP`).
