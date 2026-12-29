# Integrações e dispositivos (F8c)

Como no HA: conecta-se uma **conta** e o sistema varre e lista os aparelhos
dela sozinho. Tudo fica dentro do local: `/locais/:id/integracoes` (cards e
catálogo) e `/locais/:id/dispositivos` (lista de todos os aparelhos).

## Plugins (aberto para extensão)

Cada tipo é um plugin em `app/services/integrations/<nome>_plugin.rb`,
subclasse de `Integrations::Plugin`, registrado em `Integrations::PLUGINS`
(a ordem é a do catálogo). Nada fora do plugin pergunta "que tipo é":
controller e telas só seguem o que ele devolve.

| Método | Para quê |
| --- | --- |
| `describe key:, title:, icon:, description:, driver:` | catálogo e card (`driver` = `integrations.driver`; `nil` = só importa, sem card) |
| `setup(site, form)` | assistente "Adicionar" → `Outcome` |
| `login(integration, form)` | Reconfigurar (mesmo formulário) → `Outcome` |
| `connect_locals(integration, params)` | variáveis da tela de login (QR) |
| `logged_in?(integration)` | a tela pergunta a cada 3 s; `true` = logou e a varredura já está na fila |
| `inventory(integration)` | lista da conta (formato abaixo) |
| `device_secret(integration, entry)` | segredo gravado no aparelho adotado (padrão: `entry["secret"]`) |
| `custom_sync?` / `sync!` | varredura própria (Alexa) |
| `reconfigurable?` | mostra "Reconfigurar" |

`Outcome.to`: `:found` (encontrados), `:connect` (passo de login), `:index`,
`:devices` ou `:form` (formulário de novo com `alert`).

Telas do plugin: `web/integrations/forms/_<key>.html.erb` (campos do
assistente e do Reconfigurar) e, se precisar, `web/integrations/connect/_<key>`
(QR, captcha, 2FA). **Integração nova = classe + linha em `PLUGINS` +
partial do formulário.**

Mapas de categoria/modelo → pontos são dados: `config/device_maps/tuya.yml`
(códigos de dp) e `config/device_maps/miot.yml` (propriedades MIoT). No
Tuya, além de nome, unidade e capacidade, o código leva `risk` (sirene =
crítico) e as chaves de endereço `decode`/`field`/`match`/`hold_s`/
`push_only`: valor empacotado (ex.: `initiative_message` da câmera, base64
de JSON com `cmd: ipc_motion`) vira ponto por `Points::Decode`
(decodificador novo = uma linha em `DECODERS`), volta a falso sozinho
depois de `hold_s` (`PointHoldJob`) e, com `push_only`, só conta quando o
aparelho empurra (o estado completo repete a última mensagem). Lote 6:
`patterns` (família numerada, ex.: `switch_modeN` → "Botão N"), `gateways`
(categorias de hub), `read_only` (dp gravável que não vira comando, ex.:
motor da fechadura), `state_class`, decodificador `value` com `unmatched`
(enum → sim/não: `pir`/`none` → movimento, `master_state` alarm → problema)
e capacidade `event` (botão, campainha, destravou por digital): o ponto de
evento dispara gatilho a cada aviso, mesmo repetido (`Point#report!` e
`Triggers.changed_into?` olham a capacidade, não o aparelho).

## Inventário, varredura e adoção (`Integrations`)

Entrada: `{id, kind (driver do aparelho), match_drivers, name, manufacturer,
model, category, room, online, sub, secret, address, poll_s, match, state,
points: [atributos de ponto]}`, guardada cifrada em `integrations.inventory`.
`match_drivers` = drivers que são o mesmo aparelho (Tuya: `tuya_cloud` e
`tuya_local`); `address.via` = id do hub do sub-dispositivo. Depois da
varredura e da adoção o plugin grava o estado atual (`Plugin.refresh`).

- `sync!` (botão "Sincronizar agora" → `SyncIntegrationJob`; periódica pelo
  `Polling`, `poll_s` padrão **6 h** nas contas novas): status `syncing` →
  `ok`/`error`.
- Aparelho já cadastrado casa por `driver + external_id` (com qualquer driver
  de `match_drivers`; Tuya: device_id;
  Xiaomi: did; MQTT: ieee) ou, com `"match" => "host"`, pelo IP (DVR que veio
  do `go2rtc:importar`). **Nunca duplica**: liga à integração, troca a
  chave local/token se mudou e o IP (Xiaomi).
- Sumiu da conta: `devices.removed_at` ("Removido da conta"); nada é apagado.
  Voltou: limpa.
- Novo na conta (a partir da 2ª varredura): notificação `integracao`
  "Novo dispositivo encontrado" e o badge "N novo(s) para adicionar" no card.
  O aviso adota sem abrir a tela (`Integrations::NewDevices`, issues#122): até
  3 novos, um aviso por aparelho com "Adicionar em <cômodo>" e "Ignorar"; mais
  que isso, um só com "Adicionar todos" e "Ignorar todos". Cômodo sugerido:
  cômodo da nuvem, palavra do nome igual a uma área, área do último aparelho
  adotado da integração, senão sem cômodo. Aparelho crítico
  (`Integrations.critical?`: portão, sirene, alarme, fechadura, irrigação/
  válvula, bomba, piscina, ou ponto `critical`/`gate`/`lock`) só tem
  "Ignorar"; o toque no corpo abre os encontrados. O botão exige o papel de
  gerenciar o local, reconfere crítico e "já adotado" na hora e nunca manda
  comando ao aparelho. Ignorados ficam em `settings["ignored"]` (gravação
  atômica: `ok!`/`error!` só mexem na chave deles), saem dos pendentes e do
  aviso e aparecem nos encontrados com o selo "Ignorado"; adotar tira o selo.
- Lote 8: ponto que o mapa de dados passou a trazer (cor da lâmpada, evento
  do robô) entra no aparelho já cadastrado na próxima varredura
  (`Integrations.add_points`; casa pelo endereço `dps` ou `siid/piid/eiid`).
  O que já existe não muda (nem o endereço: mapa novo em ponto antigo pede
  ajuste de dado).
- `adopt!(integration, {id => área})`: área existente, `new:<cômodo>` (cria) ou
  vazia; a sugestão vem do cômodo da nuvem. Cria aparelho e pontos (chave do
  ponto única no local).
- **Nomes por canal na adoção (issues#121)**: aparelho com 2+ canais de nome de
  fábrica ("Interruptor 1..4", "USB 1", "Luz 2"; a lista é
  `Point::DEFAULT_CHANNEL_NAMES` + o rótulo da capacidade, ver
  `docs/saude-aparelhos.md` "Canal sem nome") ganha, na tela de encontrados, o
  card "O que cada botão acende?" com um campo por canal
  `channel[<id do inventário>][<identidade>]` (identidade pelo
  `Integrations::IDENTITY`/código do dp: `dps-1`, `siid-2_piid-1`, `code-switch_1`;
  `Points::ChannelName.field_key`), já com a sugestão do cômodo da conta + nº
  (`Points::ChannelName.suggest_for_entry`, o mesmo serviço da Saúde). Vale para
  "Adicionar selecionados" e "Adicionar todos" (`adopt!(integration, picks, names)`).
  Em branco ou inválido (vazio, > 60, nome de fábrica) o canal fica com o nome de
  fábrica, sem travar a adoção, e cai na pendência "Canal sem nome" da Saúde dos
  aparelhos. O app recebe os mesmos campos pelo AppScreen.
- **Nome técnico**: canal já nomeado mostra o nome de fábrica só como detalhe
  (tile da página do aparelho e subtítulo da página do ponto: "Interruptor 3 · dp 3"),
  sem coluna nova: o nome do ponto de mesma identidade no inventário
  (`integration.found`), senão o dp/código do `address` (`Points::ChannelName.technical`).

## Tipos

- **Tuya / Smart Life** (`Tuya::Cloud`, Lote 6): igual à integração
  oficial `tuya` do HA (tuya-device-sharing-sdk 0.2.x, client id do HA):
  código de usuário → `POST apigw.iotbing.com/v1.0/m/life/home-assistant/qrcode/tokens`
  → QR `tuyaSmart--qrLogin?token=…` → poll em `.../tokens/:token` → tokens.
  Pedidos assinados (HMAC sobre os cabeçalhos + query cifrada + corpo
  cifrado) e cifrados (AES-128-GCM, `{"encdata": …}`); o access token se
  renova sozinho. Lista: `users/homes` → `ha/home/devices` (com `status`
  = estado atual, `sub`, `local_key`); por aparelho `devices/:id/status`
  (mapa dpId → código/tipo), `specifications` (o que é gravável) e o cômodo
  (controle IR virtual responde texto vazio: vira `{}`).
  - **Aparelho da nuvem = driver `tuya_cloud`**: comando por código do dp
    (`POST /v1.1/m/thing/:id/commands` `{"commands": [{code, value}]}`, valor
    bruto pela escala do ponto); o ponto leva `address.code`. Até o eco do
    MQTT chegar, o ponto fica com o valor pedido.
  - **Sub-dispositivos do hub** (Zigbee, IR) entram e são adotáveis, com
    `address.via` = hub. A API não diz o pai: filho com a mesma chave local de
    um hub (categoria em `gateways`) é dele; senão, o único hub sem filho na
    própria chave (o hub Zigbee tem chave própria e os filhos dividem outra).
  - **Tempo real** (`Tuya::CloudListener`, worker, `TUYA_CLOUD_LISTENER=off`
    desliga): `POST /v1.0/m/life/ha/access/config` (linkId próprio) → MQTT
    TLS na `url` com clientId/usuário/senha → assina `topic.devId.sub` de cada
    aparelho da conta que está no local. `protocol` 4 = status (`dpId` ou
    `code` → ponto, conta `push_only`); 20 = `online`/`offline`. Ao conectar
    lê o estado de todos (2 pedidos); a credencial vence (`expireTime`, até
    2 h) e reconecta; caiu = aparelhos `tuya_cloud` indisponíveis e espera
    crescente até 60 s. Sem aparelho adotado não conecta. Reserva: a
    varredura da conta (6 h) regrava o estado; não há leitura por aparelho
    (`poll_s` 0).
  - **Convivência com o LocalTuya**: o mesmo device_id já no local como
    `tuya_local` (importado do HA) não duplica: a varredura liga à conta,
    atualiza a chave, grava o `code` em cada ponto e o estado da nuvem; o
    comando continua **local** (sem IP no aparelho, ou com a conexão local
    que nem abriu, vai pela nuvem; `docs/confiabilidade.md`).
  - **Da nuvem para a rede local** (issues#416): o `tuya_cloud` com local_key
    achado na rede vira `tuya_local` (seção "Tuya da nuvem para a rede local").
  - **Fechadura** (`videolock`/`jtmspro`): só estado, bateria e eventos
    (campainha, alarme, destravou por digital/senha/cartão…). Destravar pela
    nuvem não existe na API de compartilhamento (o HA também não oferece); o
    motor é `read_only` e de risco crítico. **Controle IR** (`wnykq`): a TV
    virtual (`infrared_tv`) entra sem pontos, como no HA (a API de
    compartilhamento não manda tecla IR). O **ar IR** (`infrared_ac`,
    issues#402) ganha Ligado, Modo, Temperatura desejada e Ventilação pelo
    bloco `ir_acs` do `tuya.yml` (risco sensível). O caminho principal é o
    **local** (conjunto de códigos da biblioteca aberta pelo hub IR, issues#414);
    sem conjunto, comando e leitura pela OpenAPI do projeto Tuya IoT (ver
    "Ar-condicionado IR da Tuya"). **Câmera** (`sp`): ajustes, sirene crítica e movimento;
    o vídeo continua pelo go2rtc (RTSP/ONVIF).
  - **Conectar no MA não derruba o HA**: cada login por QR gera um par de
    tokens próprio (terminal próprio) e o MQTT usa linkId próprio; nada
    renova ou revoga o token do HA. Conferido em 30/10/2026: depois do login no
    MA a integração `tuya` do HA seguiu sem erro. Risco residual: a Tuya pode
    limitar o número de sessões por conta (não visto).
- **Xiaomi** (`Miio::Cloud`): login próprio (nunca o OAuth do `xiaomi_home`
  do HA). Senha (MD5 + `_sign`), captcha (imagem na tela, texto de volta) ou
  QR do Mi Home (`longPolling/loginUrl`), que é o caminho quando a Xiaomi
  pede 2FA. O `lp` do QR vale **uma** requisição (largar por timeout e
  repetir dá 403): o `XiaomiQrLoginJob` segura uma só, numa thread do
  worker, até o QR vencer (~5 min); a tela só lê o estado e mostra
  "QR expirou, gere outro." quando vence. API do app cifrada em RC4 (`gethome`, `get_device_cnt`,
  `home_device_list`), servidor escolhido ou todos. Pontos: robô pelo
  `Miio::Vacuum`; o resto pela especificação pública do miot-spec.org.
- **Alexa** (Lote 3, `Alexa::Auth`): sessão própria pelo login da Amazon
  no navegador da pessoa (o mesmo OAuth do app Alexa que o `alexa_media`
  usa: PKCE, `/auth/register`, cookies por `/ap/exchangetoken/cookies`). A
  senha e o 2FA ficam na página da Amazon; aqui só chegam o código de uso
  único (no endereço final, colado na tela) e, depois, o refresh token e os
  cookies, cifrados. Recusa (401/403) renova sozinha uma vez e repete; se a
  renovação falhar, o card fica "Com erro" e pede "Reconfigurar". Colar
  cookies (`Alexa::Import`) continua como modo avançado, sem renovação.
  Varredura = lista de Echo; cada Echo é um ponto `speaker` (`announce`,
  `speak`, `routine`).
- **Câmera RTSP / ONVIF** (Lote 3, `CameraPlugin`, `Onvif`): uma câmera
  por integração. RTSP: cola o endereço; usuário e senha saem da URL (a
  senha só nas credenciais cifradas e no aparelho). ONVIF: IP, porta e
  conta; lê fabricante, modelo, perfis e o RTSP de cada perfil e, se a
  câmera tem eventos, cria o ponto `motion` (PullPoint, `Onvif::Listener`).
  Vira aparelho `go2rtc` como o do DVR (`docs/cameras.md`).
- **Câmera Tapo (TP-Link)** (`TapoPlugin`, `Tapo`): a câmera ONVIF acima já
  na porta 2020 com a conta da câmera, recursos por modelo
  (`config/device_maps/tapo.yml`), falar pela fonte `tapo://` do go2rtc e,
  opcional, privacidade/LED/detecção/sirene pela API local
  (`Tapo::Client`; `docs/cameras.md`).
- **Câmeras / DVR** (`Isapi`): ISAPI Hikvision com Digest
  (`/ISAPI/System/deviceInfo`, `/ISAPI/Streaming/channels`), um aparelho
  `go2rtc` com um ponto `stream` por canal no substream (x02). O
  `Go2rtcSyncJob` põe as câmeras no go2rtc (sem arquivo de config, PUT e
  DELETE respondem 400 e valem; stream que falha vai para o log e o ponto
  fica `unavailable`, sem parar os outros). Câmera avulsa de qualquer marca: "Câmera RTSP / ONVIF" abaixo.
- **MQTT / Zigbee2MQTT**: sem conta; o card liga os aparelhos `mqtt` do local
  (a descoberta continua no `Mqtt::Z2m`). Pareamento, nome e rede do Zigbee:
  seção "Zigbee" abaixo.
- **Google Agenda / ICS** (F9, `CalendarPlugin`, `Calendars`): modo **link
  iCal** (o "endereço secreto no formato iCal" do Google ou qualquer .ics;
  links cifrados nas credenciais, baixados pelo `SafeHttp`) ou modo **conta
  Google** (OAuth só leitura, `Calendars::Google`; aparece só com
  `GOOGLE_CLIENT_ID` + `GOOGLE_CLIENT_SECRET`; URI de retorno a cadastrar no
  Google Cloud: `https://<host>/integracoes/oauth/retorno`). Agenda
  compartilhada só como "livre/ocupado" entra pelo `POST /freeBusy`, com os
  horários como eventos `Ocupado` (`busy: true`, sem título); evento de tipo
  diferente do comum guarda `type` (`birthday`: os aniversários moram na
  agenda principal desde 2024). Um ponto
  `calendar` por agenda no dispositivo virtual `calendar:<integração>`: eventos
  de ontem a +31 dias em `address.events`, valor = evento de agora ou o
  próximo (`{summary, start, end, all_day, location, now}`), refeito a cada
  minuto por `Integrations.tick` (RunSchedulesJob). Leitura a cada 15 min
  (`poll_s`). Gatilho `calendar` e condição `calendar` da DSL. O retorno OAuth
  (`/integracoes/oauth/retorno`, `state` assinado com o id da integração) é
  genérico: plugin novo com OAuth implementa `oauth_callback`.
- **Importar do Home Assistant**: arquivo `core.config_entries`; entram as
  entradas do LocalTuya (`Tuya::Import`, idempotente). O resto do arquivo é
  descartado.

Card da integração (F8d): uma ação principal, "Ver dispositivos", e o menu
"⋯" (técnico+) com Sincronizar agora, Reconfigurar, Intervalo e Remover.

**Novo** só vale para o aparelho adotado de uma varredura (`devices.discovered_at`,
gravado no `adopt!`) que ainda não teve nenhum contato (`last_seen_at` nulo),
por até 7 dias. Os demais (inclusive DVR casado por IP e virtuais) mostram
Online / Offline / Com erro.

### Clima (Lote 4, `WeatherPlugin`)

Previsão do tempo de um provedor em `Weather::PROVIDERS` (padrão Open-Meteo,
grátis e sem chave). A localização é a latitude e longitude do local
(cadastro do local); dá para informar outra só nesta integração (campos
vazios = a do local). Vira o aparelho virtual "Clima" com o ponto `weather`
(valor = condição com os nomes do HA: `sunny`, `partlycloudy`, `rainy`…;
agora, previsão por dia e por hora em `address`) e um `measure` por medida
que o provedor informa (temperatura, sensação, umidade, vento, chance de
chuva hoje). Lê a cada 30 min. **Provedor novo** = classe em
`app/services/weather/providers/` (`describe key:, label:, needs_key:` e
`fetch(lat:, lon:, zone:, api_key:)` no formato comum de `Weather`) + nome em
`PROVIDERS`; chave do provedor fica cifrada na integração.

### Sistema (Lote 4, `SystemPlugin`)

O próprio servidor como pontos do aparelho virtual "Sistema": disco usado
(%) e livre (GB), último backup e "Backup atrasado" (mais de 26 h; lê a pasta
`BACKUP_DIR`, padrão `/backups`, montada só leitura no servidor da casa),
integrações com erro (número e nomes), automações ligadas, execuções e falhas
em 24 h, execuções em andamento, pontos sem sinal, a versão do Minha Automação
(tag da imagem e commit) e o sistema do servidor (o kernel, `Linux 6.12…`: o
`installed_version` dos tiles "Core" e "Sistema" do HA). Lê a cada 5 min. Medida
nova = uma entrada em `SystemPlugin::METRICS`; medida sem leitura no servidor
não cria ponto.

## Tuya da nuvem para a rede local (issues#416, `Tuya::GoLocal`)

O aparelho adotado pela conta entra como `tuya_cloud`. Com local_key e sem
`address.via` (o sub-dispositivo do hub fica na nuvem: o comando local dele é
pelo hub), ele vira `tuya_local` quando é achado na rede **e** responde a uma
leitura de estado com a chave (só leitura, nunca comando). A promoção muda só o
driver e grava `address.host`/`version` (porta só se não for 6668), liga o
ouvinte (`listen`, com o ajuste) e mantém id, integração, `external_id`, chave,
os pontos (mesmos ids) e o `address.code` de cada ponto, que é a nuvem de
reserva do comando. AuditEvent `device.go_local` com `from_driver`,
`to_driver`, `host`, `version` e `source` (`udp`, `probe`, ou `manual` pelo
botão, com `found_by` dizendo onde achou). A varredura seguinte
não desfaz: `match_drivers` casa o `tuya_local` e não mexe no driver.

Onde achar o IP, nesta ordem:

1. **Anúncio UDP** fresco (`announced_host` das últimas 24 h, o `POST
   /tuya/announces` agora grava também no `tuya_cloud`), a versão anunciada
   primeiro e depois 3.5, 3.4, 3.3. Anúncio fresco que não respondeu = chave
   errada: a sonda não ajuda.
2. **Sonda da sub-rede** (`Tuya::Probe`), para quem não tem anúncio fresco.
   O worker roda na rede bridge do Docker e não enxerga a LAN pela própria
   interface: a faixa vem de `MDNS_SUBNET` e, sem ela, do /24 do `APP_HOST`
   quando é IPv4 privado; sem nenhum dos dois, só vale o anúncio. Só faixa
   privada (10/8, 172.16/12, 192.168/16) e até 1024 endereços (maior é
   recusada com log). Etapa 1: TCP na 6668 com 300 ms, até 32 ao mesmo tempo,
   pulando o IP de aparelho com o ouvinte conectado (aparelho de conexão
   única). Etapa 2: leitura de estado com a chave em 3.5, 3.4 e 3.3; IP casado
   sai da lista. Tetos: 120 s e 200 tentativas por varredura.

Quem pede, sempre pelo `GoLocalJob` (fila slow, uma busca por instalação por
vez): a adoção e a varredura da conta (`TuyaPlugin.refresh`), o anúncio (uma
vez por hora por aparelho), o reparo das 07:30 (`docs/confiabilidade.md`, passo
`probe`) e o botão **Usar a rede local** da página do aparelho (técnico+, web
`POST /dispositivos/:id/rede-local`, API `POST /api/v1/devices/:id/go_local`
→ 202, 409 com outra busca, 422 fora do Tuya ou sem chave). A sonda automática
roda no máximo uma vez por dia por instalação (`probed_on` em
`tenants.settings["tuya"]`; a do reparo é à parte); a do botão, sempre. O
estado do botão fica 10 min no cache por aparelho e sai no GET do aparelho
(`local_search` `{status: searching|ok|not_found, at, host}`, o IP só para
técnico+; só no GET do aparelho, não na lista); a web se recarrega e o app relê a cada 3 s enquanto procura.

A página do aparelho (web e app) mostra o selo **Rede local** ou **Nuvem** em
todo Tuya, para qualquer papel, pelo campo `connection_mode` (`local`|`cloud`,
nil fora do Tuya; `tuya_local` sem IP = `cloud`): é texto comum, o driver
continua só com `reveal`. `can_go_local` diz se o botão aparece.

Ajustes da instalação em `tenants.settings["tuya"]`, Configurações → Sistema
(só administrador muda; chega ao app pelo AppScreen): `auto_local` (levar para a
rede local sozinho) e `listen_on_local` (ligar o ouvinte ao levar; desligue se o
LocalTuya do HA ainda estiver conectado), os dois ligados quando ausentes. Com
`auto_local` desligado, adoção, varredura, anúncio e reparo não promovem; o
botão funciona sempre. Sem o ouvinte, a promoção não mexe no `poll_s` (a
entrada da nuvem vem com 0); o MQTT da conta segue atualizando
(`TuyaLocal.report` com `cloud: true`).

## Lista de dispositivos e página do dispositivo

`/locais/:id/dispositivos`: tabela (nome, fabricante/modelo, área,
integração, pontos, situação), filtros (integração, área, situação: Online
/ Offline / Com erro (pelo último contato) / Novo / Removido da conta), busca e
paginação (50). Ações em massa (técnico+): mover de área, ligar/desligar a
leitura periódica (30 min / 0) e remover.

Página do dispositivo: diagnóstico (situação, último contato, IP, versão,
integração, leitura, último erro de leitura em `devices.last_error`, falhas
recentes de qualidade), **Reconectar** (`PollDeviceJob` com `reconnect`),
**Atualizar agora** e **Onde é usado** (painéis, automações, cenas,
espelhamentos, avisos, alertas e agendas que citam os pontos, por id ou
chave).

## Substituir aparelho (`Devices::Replace`)

Troca o aparelho (ou o caminho até ele) sem refazer painéis, automações,
cenas, ligações, avisos, alertas, helpers, de-para e histórico. Serve para
qualquer driver; o caso que motivou foi o hub Zigbee da Tuya (`tuya_cloud`
com `address.via`) trocado por um coordenador próprio com o Zigbee2MQTT: o
sensor pareado de novo entra pelo `Mqtt::Z2m.discover!` como aparelho **novo**
(`mqtt`, `external_id` = ieee).

**Como:** página do aparelho antigo → **Substituir por…** (técnico+) →
escolhe o aparelho novo do mesmo local → mapeamento ponto antigo → ponto
novo, já sugerido e editável (caixa **Inverter** nos pontos verdadeiro/falso)
→ **Ver prévia** (o que muda, quantas referências continuam certas, ponto
novo que já era usado em algo, pontos sem par, destino do aparelho antigo) →
**Substituir**. Na API: `GET /api/v1/devices/:id/replace?new_device_id=`
(aparelhos possíveis e pares sugeridos), `POST /api/v1/devices/:id/replace`
(`new_device_id`, `pairs: [{old, new, invert}]` ou `map: {antigo: novo}` +
`invert: [antigos]`, `retire`, `preview: true` só mostra) e
`POST /api/v1/devices/:id/replace/undo`. O app usa a tela da web (AppScreen).

**O que acontece** (uma transação): para cada par, o **ponto antigo fica**
(mesmo id, chave, nome, área, risco, histórico, ícone, exposição) e passa ao
aparelho novo levando do ponto novo `address`, `scale`, `offset`, `writable`,
`data_type`, `unit`, `min`/`max`/`step` (e as opções, em enum). Ajustes da
pessoa guardados no endereço (`stale_open_s`, `notify_s`) ficam; ponto sem
área própria fica com a área do aparelho antigo. O ponto novo duplicado é
apagado (o que já apontasse para ele se perde: a prévia avisa). Como o id do
ponto não muda, nada que aponta para ele muda. Ponto novo sem par fica como
está; ponto antigo sem par fica no aparelho antigo. Aparelho antigo
(`retire`): `remove` = `removed_at` se não sobrou ponto, senão desativado;
`disable`; `keep`. A descoberta do z2m depois não duplica (casa pelo
`json_path`, que agora está no ponto antigo).

**Sugestão** (`config/device_replace.yml`, aberto/fechado: equivalência nova
= uma linha): nota por capacidade, tipo do valor, `device_class`, unidade,
nome e propriedade equivalente (`aliases`: `doorcontact_state` ↔ `contact`,
`va_temperature` ↔ `temperature`…), escolha gulosa sem repetir ponto novo.
Par com tipo de valor incompatível é recusado.

**Inverter:** campo genérico `address.invert` (`Points::Decode.invert`),
aplicado no `Point#from_raw`/`to_raw` (Tuya, Shelly, Z-Wave, SwitchBot…) e no
MQTT (leitura e payload do comando). A sugestão compara o sentido do
verdadeiro dos dois pontos (`closed_when_true` no YAML lista as propriedades
em que o bruto verdadeiro = fechado, como o `contact` do z2m, e
`payload_on: false` desfaz isso). Atenção: a descoberta do z2m já guarda
`payload_on: false` no contato (aberto = verdadeiro, como o
`doorcontact_state` da Tuya), então do hub Tuya para o z2m **não** inverte;
um ponto MQTT feito à mão com `contact` cru é que pede inverter.

**Desfazer:** AuditEvent `device.replace` (no aparelho antigo) guarda o antes
de cada ponto e os atributos do ponto novo apagado. **Desfazer** (página do
aparelho antigo ou API) devolve os pontos com o endereço de antes, recria os
pontos novos com o mesmo id e devolve `removed_at`/`disabled`; marca
`undone_at` e grava `device.replace_undo`. Uma vez só por substituição.

**Ficar com o nome antigo** (`take_name`, caixa na tela e parâmetro na API):
o aparelho novo passa a se chamar como o antigo; num aparelho do z2m o nome
vai também para a ponte (ver "Zigbee" abaixo).

## Zigbee: assistente de pareamento, nome e rede (`Pairing`)

O que antes era feito à mão por comandos na migração dos 28 aparelhos
(`permit_join` por MQTT, ler o log do z2m, adivinhar quem entrou por
bateria/estado/ordem, `Devices::Replace` e `bridge/request/device/rename`)
virou produto. É genérico: a **capacidade de pareamento é do plugin de
integração** (`Integrations::Plugin.pairing_bridge` → adaptador
`< Pairing::Adapter`); o zigbee2mqtt é o primeiro (`Mqtt::Z2m::Bridge`).
Telas, sugestão, regra do nome e desenho do mapa ficam em `Pairing` e não
sabem de z2m. **Aberto/fechado:** outra ponte (Z-Wave JS, ZHA por MQTT…) =
adaptador com `key` (= chave do plugin), `available?`, `owns?`, `owned`,
`open!`/`close!`, `rename!`/`name_error`, `request_map!`/`graph`, `routers`
+ `pairing_bridge` no plugin; o ouvinte dele grava `PairingBridge` e
`PairingJoin`.

**Onde:** Dispositivos do local → **Parear aparelho Zigbee** (técnico+; só
aparece com broker, no local do z2m e depois de a ponte ter falado ou de
haver aparelho dela) e **Rede Zigbee** (qualquer papel). Rotas:
`/locais/:id/parear/:protocolo` (+ `ao-vivo`, `abrir`, `fechar`,
`aparelho/:join_id`, `.../novo`, `.../dispensar`) e `/locais/:id/rede/:protocolo`
(+ `mapa`). O app abre as mesmas telas pelo AppScreen (o quadro ao vivo vira
o bloco `reload`; o mapa em SVG é só da web, a tabela traz o "Ligado a").

**Assistente:**
1. **Abrir pareamento** publica `zigbee2mqtt/bridge/request/permit_join`
   `{value: true, time: 254[, device: <roteador>]}` (`value` para o z2m 1.x,
   `time` para o 2.x; "Abrir por" um roteador perto do aparelho). Abrir de
   novo renova; **Fechar** manda `time: 0`. O prazo mostrado vem do
   `bridge/info` (`permit_join_end` do 2.x ou `permit_join_timeout` do 1.x) e
   do `bridge/response/permit_join`, gravado em `pairing_bridges.permit_until`
   pelo ouvinte.
2. **Ao vivo** (quadro que se recarrega a cada 2 s): os eventos do
   `bridge/event` (`device_joined`, `device_interview` started/successful/failed,
   `device_leave`) viram `pairing_joins` (um por aparelho; entrar de novo
   recomeça a decisão) com modelo, fabricante, descrição e suportado; a
   descoberta (`bridge/devices`) liga ao aparelho daqui (`device_id`), grava
   a alimentação e assina o tópico na hora (`Mqtt::Listener.rescan!`); o sinal
   chega na primeira mensagem do aparelho. Entrevista que falhou mostra a dica
   "resete de novo perto de um roteador".
3. **Continuar** (aparelho entrevistado): **É novo** = nome + área (o nome vai
   para a ponte) ou **Substitui um aparelho existente** = lista do
   `Pairing::Suggest`, do mais provável ao menos, com os motivos: pontos que
   combinam (nota do `Devices::Replace`), bateria nos dois (ou só num: perde
   nota), mesmo estado agora nos pares verdadeiro/falso, o antigo parou de
   responder (mais nota se foi nas últimas 2 h: é o que acabou de ser
   resetado; empate = quem parou por último) e mesmo modelo. "Substituir este"
   abre a tela do Substituir já com o novo, a caixa "fica com o nome" marcada
   e a volta para o assistente; aplicar marca a entrada como resolvida (o
   desfazer reabre). **Ignorar** só tira da lista.

**Renomear de verdade (escolha: o nome vai para o z2m).** O nome daqui
continua seguindo o `friendly_name` (fonte única, tópicos e frontend do z2m
iguais), e renomear aqui (web, API, app, "É novo", "fica com o nome") publica
`bridge/request/device/rename` `{from: <ieee>, to, homeassistant_rename: true,
transaction: "ma-rename-<id>"}` (`Device` → `Pairing.renamed`, fora quando o
nome veio da própria descoberta: `bridge_naming`). Até o z2m confirmar, o
aparelho guarda `address.rename_to` e a descoberta **não** sobrescreve o nome
com o antigo; broker fora na hora = fica pendente e vai de novo ao reconectar
(`Z2m.connected`) e a cada `bridge/devices` (no máximo 1 por minuto). Se o
z2m recusa (nome em uso…), o nome volta ao de lá e a página do aparelho
mostra o erro (`address.rename_error`). Nome que o z2m não aceita (`#`, `+`,
barra no começo/fim, "/número" no fim) é recusado na validação. Por que não
a alternativa "a descoberta deixa de sobrescrever quando a pessoa renomeou":
o z2m e o MA ficariam com nomes diferentes para sempre (tópico com um nome,
tela com outro, frontend do z2m com o ieee) e renomear no z2m depois não
chegaria mais aqui.

**Rede:** `Pairing::Network` = uma linha por aparelho da ponte com papel
(coordenador/roteador/final, do `type` do `bridge/devices` em
`address.mesh.role`), alimentação, sinal (`linkquality` de cada mensagem, em
`address.mesh.lqi`, regravado só com mudança de 10+ ou a cada 5 min),
último visto, bateria (`battery_point_id`, que a descoberta agora preenche) e
situação (a disponibilidade `<nome>/availability` do z2m marca
online/offline); resumo com sinal fraco (< 40), bateria baixa (< 20%) e sem
resposta. **Atualizar mapa** pede `bridge/request/networkmap`
`{type: "raw", routes: false}`; a resposta (`bridge/response/networkmap`, pode
levar um minuto; a tela espera recarregando) fica em
`pairing_bridges.network_map` e vira grafo genérico (`Bridge.graph`) e
desenho (`Pairing::MapLayout`: coordenador no meio, roteadores no anel de
dentro, finais no de fora perto do pai; linha grossa = pai/filho; cor pelo
sinal) num SVG simples, sem biblioteca. A tela de Saúde dos aparelhos pode
linkar para `/locais/:id/rede/zigbee2mqtt`.

**Testes:** `spec/support/fake_mqtt_broker.rb` (broker falso: guarda o que
seria publicado e entrega mensagens ao ouvinte de verdade);
`spec/services/zigbee_pairing_spec.rb` e `spec/requests/zigbee_pairing_spec.rb`.
Nunca publique em MQTT real nos testes.

## Conectar (passo a passo do usuário)

**Smart Life:** no app, Eu → engrenagem → Conta e segurança → copiar o
**Código de usuário**. No local: Integrações → Tuya / Smart Life → colar →
Continuar → escanear o QR pelo app (botão de leitura no Início) → Autorizar.
A tela vai sozinha para "Dispositivos encontrados" (os Zigbee aparecem com
"pelo hub …"); marque e "Adicionar". O que já veio do LocalTuya fica em "já
no local" e continua local.

**Alexa:** Integrações → Alexa (Amazon) → país da conta → Continuar →
"Abrir o login da Amazon" (nova aba) → e-mail, senha e o código de duas
etapas, se pedir → a Amazon termina numa página de erro / "não
encontrada" (é esperado) → copie o endereço inteiro da barra e cole em
"Endereço da página depois de entrar" → Conectar. O código vale poucos
minutos; se expirar, abra o link de novo. No celular, use o navegador (o
app da Amazon não deixa copiar o endereço).

**Câmera:** Integrações → Câmera RTSP / ONVIF → RTSP (cole
`rtsp://usuario:senha@IP:porta/caminho`) ou ONVIF (IP, porta ONVIF,
usuário e senha) → Continuar → marque e "Adicionar".

**Xiaomi:** Integrações → Xiaomi → e-mail/telefone/ID, senha e servidor
(ou "Procurar em todas") → Continuar. Se aparecer a imagem, digite o texto e
a senha de novo. Se pedir duas etapas, use "Entrar com o QR code" e escaneie
pelo Mi Home.

## Cor de lâmpada e eventos do robô (Lote 8)

- **Cor** (`Points::Color`): ponto de capacidade `color`, comando `set` com
  `{"hs": [h, s]}`, `{"rgb": [r, g, b]}`, `"#rrggbb"`, `{"kelvin": k}` ou
  `{"mireds": m}` (e `"v"` 0 a 100 opcional). Como chega no aparelho vem de
  `address.color`, montado pelo mapa: `hs` = formato (`Points::Color::FORMATS`:
  `hsv_json`, `hsv_hex`, `rgb_int`; `via` troca o formato por driver, ex.: Tuya
  JSON na nuvem e hex na LAN), `temp` = endereço irmão + faixa
  (kelvin → bruto linear) e `mode` = endereço irmão do modo (`colour`/`white`).
  O driver grava tudo num pedido (`Point#raw_writes`). Tuya: `colour_data_v2`
  e `colour_data` em `tuya.yml` (irmãos por código). Xiaomi: `color` (RGB
  inteiro) e `color-temperature` (kelvin) em `miot.yml` (irmão pelo nome, no
  mesmo serviço). Na tela, o seletor de cor do navegador. Validado no Dell
  numa lâmpada Tuya 3.3 pela LAN (vermelho, 3000 K e volta ao estado inicial).
- **Eventos do robô** (`miot.yml`, `vacuum_events`): o protocolo local não
  empurra evento; cada um vira ponto `event` (`siid/eiid`, `event`) que
  dispara quando a situação (`when`: siid/piid, códigos `from` → `to`) muda
  na leitura periódica (`Miio::Vacuum.fire_events`). Limpeza começou/concluída,
  mapa concluído, base esvaziou, pano lavado e erro; mais o ponto "Limpeza
  atual" (2.40, JSON com os cômodos). Evento novo = linha no mapa.
- **Movimento da câmera Tuya**: já era ponto (`initiative_message`). O
  importador do HA liga a entidade sem aparelho (`tuya_camera_motion`) pelo
  começo do `unique_id` (= id do aparelho daqui) e pela classe do sensor.
- **Echo** (G12): comandos `sound` (id do som da Alexa,
  `amzn_sfx_doorbell_chime_01`), `play` ("PROVEDOR: busca", padrão Amazon
  Music) e `volume` (0 a 100) no ponto `speaker`, pela sessão própria
  (`Alexa::Client`). Testado só com WebMock.

## Última fala na Echo e câmera de nuvem (Lote 9)

- **Última fala às Echo** (`Alexa::LastCalled`): o histórico de voz da conta
  (`Alexa::Client#voice_history`, só leitura, no site da loja com o token
  anti-CSRF da página de atividade, como o `alexa_media`) vira atributos do
  ponto `speaker`: `last_called` (verdadeiro na Echo que ouviu, falso nas
  outras), `last_called_summary` (o que foi dito) e `last_called_timestamp`
  (ms). Lido a cada minuto (`AlexaPlugin.tick`) **só** quando alguma automação
  ligada do local tem gatilho por atributo numa Echo da conta; sem ninguém
  escutando, nada sai para a Amazon. Uso: "Alexa, boa noite" em qualquer Echo
  → gatilho `state` com `attribute: last_called_timestamp` e condição sobre
  `trigger.attrs.last_called_summary`. Atraso de até 1 min.
- **Echo completo (G12, corte)** (`Alexa::State`): na varredura/leitura
  periódica da integração, as mesmas leituras do `alexa_media`
  (`/api/devices/deviceType/dsn/audio/v1/allDeviceVolumes`,
  `/api/dnd/device-status-list` e `/api/np/player` de cada Echo ligada) viram
  pontos genéricos de cada Echo, além do "Falar" (`speaker`): **Mídia**
  (capacidade `media`: estado tocando/pausado/parado, título, artista, álbum,
  provedor, capa, volume e mudo; comandos `resume pause next previous volume
  play_media` por `/api/np/command` e pela sequência de música), **Não
  perturbe** (onoff; `PUT /api/dnd/status`) e **Último chamado** (onoff só
  leitura, marcado pelo `Alexa::LastCalled`; um gatilho nesse ponto também
  liga a leitura do histórico de voz). Ponto novo da Echo = linha em
  `Alexa::State::POINTS`. Testado só com fixture (WebMock): nenhum Echo real
  foi comandado.
- **Câmera de nuvem sob demanda**: ponto `stream` com `address.on_demand`. O
  plugin da integração do aparelho dá o endereço de agora
  (`Plugin.stream_url(point)`) e o go2rtc recebe o stream na hora do quadro
  ou do ao vivo (`Drivers::Go2rtc.prepare`); fica fora do `sync!` porque o
  endereço vence. Tuya: categoria listada em `streams` no `tuya.yml` ganha o
  ponto "Vídeo" na varredura; o endereço vem do `allocate` da API de
  compartilhamento (o mesmo do HA). Integração nova com vídeo de nuvem =
  `stream_url` no plugin.
- **Limpar cômodos por texto**: o valor do `clean_rooms` pode ser JSON ou só
  os cômodos separados por vírgula, pelo id ou pelo nome do mapa
  ("5, Cozinha"), para vir de um campo de script ou de uma consulta.

## Aparelhos da rede, mídia, Matter, IR/RF e Spotify (Pacote 1)

Nada aqui é código por marca no núcleo: cada integração é um plugin em
`Integrations::PLUGINS`, cada driver uma linha em `Drivers::REGISTRY` (e em
`Polling::DEVICES` se lê), os mapas ficam em `config/device_maps/*.yml` e o
desenho sai da capacidade do ponto.

### Peças comuns

- **`Integrations::LanPlugin`**: aparelho da rede = uma integração por
  aparelho (como no HA). `port`, `secrets` (campos cifrados na integração),
  `mdns` (serviço DNS-SD) e `probe(integration)` → uma entrada de
  inventário. Formulário comum `forms/_lan` (nome, IP, porta, segredos);
  erro de rede vira aviso na tela de encontrados.
- **Procurar na rede** (`Plugin.discovers?`/`discover`): o assistente lista o
  que se anuncia (`Mdns.browse`, ou descoberta própria como o hello do
  Broadlink) e "Usar" só preenche o IP. **Nada é cadastrado sozinho.** O
  container na rede bridge do Docker não alcança o multicast: com
  `MDNS_SUBNET` (ex.: `192.168.68.0/22`, no `.env`) o servidor também faz a
  pergunta unicast a cada IP da faixa (RFC 6762 §6.7). Conferido no Dell em
  31/10/2026: bridge sem a faixa = nada; com a faixa = HA e Matter
  respondem; rede do host = tudo (Spotify Connect etc.).
- **Capacidade `media`** (valor `{state, title, artist, album, app, source,
  volume, muted}`; comandos `on off resume pause next previous volume
  volume_up volume_down mute play_media`) e **`address.supports`**: o
  aparelho diz o que faz e `Points::Command.commands_for` corta o resto.
- **Capacidade `remote`** (controle remoto genérico, `Remotes`): códigos
  aprendidos em `address.codes` ({botão → código}); comandos `send`,
  `learn` (até 20 s) e `forget` pelo nome do botão. Transporte novo = driver
  com `send_code`/`learn` chamando `Remotes.execute`.
- **Widgets `media` e `remote`** (`Dashboards::Widgets`, também no app): o
  painel automático e a página do ponto usam o widget da capacidade
  (`describe auto:`). A Echo (`speaker`) pode usar o widget de mídia: aparece
  só o volume, o único comando dela que o widget conhece.
- `Proto` (protobuf mínimo: ESPHome, Cast), `WsClient` (WebSocket sobre o
  `websocket-driver`: webOS, Tizen, Matter) e `Device` aceitando qualquer
  driver registrado (rótulo vindo do plugin).

### Tipos

- **ESPHome** (`EsphomePlugin`, `Esphome::Client`): API nativa, TCP 6053.
  Sem chave: quadro 0x00 + varint(tamanho) + varint(tipo) + protobuf. Com a
  chave do YAML (`api: encryption: key`): Noise_NNpsk0_25519_ChaChaPoly_SHA256
  (`Esphome::Noise`, prólogo `NoiseAPIInit\0\0`, quadro 0x01 + tamanho em 2
  bytes). Senha antiga opcional; chave e senha cifradas. mDNS
  `_esphomelib._tcp`; `external_id` = MAC. Entidades → pontos pelo
  `esphome.yml` (binary_sensor pela `device_class`, sensor `measure` com
  unidade e `state_class`, switch `onoff`, light `onoff` + `dimmer`, number
  `setpoint`, button `command`, text_sensor `text`, cover `setpoint` 0–100 %,
  crítico em garagem/portão); endereço `{key, kind, …}`. Tempo real pelo
  `Esphome::Listener` no worker (uma conexão por aparelho; caiu =
  `unavailable`, volta em até 60 s; `ESPHOME_LISTENER=off`). Fora: fan,
  climate, lock, select, valve, media_player e cor da luz. O Noise foi
  conferido só contra o responder do spec.
- **Shelly** (`ShellyPlugin`, `Shelly`): mDNS `_shelly._tcp`; geração pelo
  `/shelly`. Gen1 por HTTP (`/settings`, `/status`, `/relay|light|roller/N`,
  Basic) e Gen2+ por RPC JSON em `POST /rpc` (Digest SHA-256, usuário
  `admin`). Relé/luz `onoff`, brilho `dimmer`, persiana (posição `setpoint` +
  movimento `enum`), potência, tensão, corrente e energia (kWh,
  `total_increasing`) pelo `shelly.yml`. Leitura a cada 30 s e depois de cada
  comando. Fora: tempo real (CoAP/WebSocket).
- **Tasmota** (`TasmotaPlugin`, `Mqtt::Tasmota`): pelo broker do servidor,
  com a descoberta nativa (`SetOption19 0`): `tasmota/discovery/<MAC>/config`
  e `/sensors` viram aparelho `mqtt` (relé em `stat/<t>/RESULT` →
  `cmnd/<t>/POWERn`, brilho com `lt_st`, cada número do `tele/<t>/SENSOR`
  com nome e unidade do `tasmota.yml`). Os descobridores MQTT viraram
  registro: `Mqtt::Listener::DISCOVERY` (`Z2m`, `Tasmota`; módulo com
  `topics`, `handles?`, `handle`). Fora: persiana (`rl` 3).
- **Matter** (`MatterPlugin`, `Matter::Client`): cliente do
  python-matter-server (o mesmo do HA) por WebSocket. Serviço opcional
  `matter-server` no compose, desligado (`docker compose --profile matter up
  -d matter-server`, rede do host; o worker fala em `ws://<IP>:5580/ws`).
  Nós → aparelhos `matter`; atributos → pontos pelo `matter.yml` (liga/
  desliga, nível, temperatura, umidade, ocupação, abertura, iluminância,
  bateria, potência, cortina); endereço `{node, endpoint, cluster,
  attribute}`; comando por `device_command`. **Comissionar**: em
  Reconfigurar, cole o código (MT:… ou 11 dígitos) com o aparelho já na rede
  (`network_only`). Tempo real pelo `Matter::Listener`
  (`MATTER_LISTENER=off`). Fora: energia acumulada (estrutura), Bluetooth,
  ventilador, ar e fechadura.
- **Mídia na rede** (`MediaLanPlugin`, `Drivers::MediaLan`): ponto `media`
  lido a cada 60 s; TV que não responde = "Desligada". "Ligar" por
  Wake-on-LAN só com o MAC (o broadcast UDP não sai da rede bridge).
  - **Chromecast** (`cast`, `_googlecast._tcp`, 8009): CastV2 em TLS com
    protobuf; volume, mudo, app, título, play/pausa, próxima/anterior, parar
    e tocar endereço (Default Media Receiver).
  - **LG webOS** (`webos`, 3000/3001): SSAP; volume, mudo, app, play/pausa,
    desligar e abrir endereço; client-key cifrado.
  - **Samsung Tizen** (`tizen`, 8002/8001): teclas do controle; estado por
    `/api/v2/`; sem volume exato nem tocar endereço; token cifrado.
  - **Android TV / Fire TV por ADB** (`adb`, 5555): chave RSA da integração
    (cifrada), `input keyevent`, `am start` para tocar endereço e estado por
    `dumpsys`.
- **Broadlink** (`BroadlinkPlugin`, `Broadlink`): RM mini/RM4/Pro por UDP 80
  (cabeçalho 0x38 com checksum, AES-128-CBC, `auth` 0x65). "Procurar na
  rede" pelo hello (broadcast e, com `MDNS_SUBNET`, unicast). Ponto
  "Controle" (`remote`); o RM4 Pro ganha temperatura e umidade. Modelo novo =
  linha no `broadlink.yml`. Fora: varredura de RF (0x19–0x1E).
- **IR da Tuya** (hub `wnykq`): `remotes` no `tuya.yml` dá ao hub o ponto
  "Controle"; envio pelo dp 201 (`send_ir`) e aprendizado pelo `study`, com o
  código no dp 202, pela rede local (`tuya_local`). O controle virtual de TV
  (`infrared_tv`) continua sem pontos (a nuvem de compartilhamento não manda
  tecla IR; ver d61fd1b). Fora: aprender com o ouvinte Tuya ligado no mesmo
  hub.
- **Ar-condicionado IR pela rede local** (issues#414; `IrClimate`, `IrCodes`,
  `IrCodes::Convert`): o **caminho principal** do ar IR. Na página do aparelho
  (web) ou na tela do aparelho (app, `GET/PUT/DELETE /api/v1/devices/:id/ir_climate`,
  `?q=` busca), o técnico ou dono escolhe o **transporte** (ponto `remote` do
  local cujo driver tem `send_code` e diz o formato em `IR_FORMAT`: hub IR da
  Tuya local `tuya`, Broadlink `broadlink`) e o **conjunto** (marca/modelo).
  Grava `ir_codes` (id) e `ir_transport` (id do ponto) no endereço do aparelho:
  os 4 pontos do ar são os mesmos (ids, chaves, painel, Assist, Alexa, Matter
  seguem achando), e a varredura/Sincronizar não mexem nessas chaves. Com
  conjunto, o `Drivers.for` do ar devolve o `IrClimate::Driver` (comando pela
  fila de sempre: papel x risco, sombra, Reliability), **nunca** a OpenAPI,
  mesmo com Access ID/Secret; o `IrAc.refresh` pula o ar, a nuvem dizendo
  offline não derruba e a Saúde `ir_ac_credential` não acusa.
  - **Códigos:** `config/ir_codes/climate/<id>.json` (JSON de climate do
    SmartIR, MIT, sem mudança; hoje todos os da Midea em Broadlink Base64 e
    Raw do ESPHome), `index.yml` (a busca só lê ele) e `mapping.yml` (nomes do
    SmartIR → valores do MA: cool→frio, heat→quente, auto/heat_cool→auto,
    dry→secar, fan_only→ventilar; low→baixa, mid/med/medium→média, high→alta,
    auto; o que não casa fica fora). Somar marca = copiar o JSON + linha no
    índice, por PR (`config/ir_codes/README.md`).
  - **Conversor:** tudo passa por pulsos em µs. Broadlink (unidade 269/8192 ms
    ≈ 32,84 µs, 0x00 + 2 bytes big-endian acima de 255) ↔ pulsos ↔ Tuya
    (Base64 de inteiros de 16 bits little-endian, o mesmo do aprender pelo dp
    202; pulso acima de 65535 µs é cortado, só a pausa final passa disso).
    Código vazio ou inválido = erro, nunca manda nada. O Tuya local manda pelo
    dp 201 (`send_ir`, `head` vazio, `key1` = `key_prefix` + código), pela
    conexão viva do ouvinte quando ele está ligado.
  - **Estado = último comando** (IR não tem volta): só o Ligado liga/desliga;
    com o ar ligado, mudar ajuste manda o código do estado inteiro (modo →
    ventilação → temperatura; irmão sem valor = `default` do mapa) e grava o
    que de fato foi; com o ar desligado, mudar ajuste só grava (vai junto no
    próximo ligar); desligar manda o `off`. Combinação que o conjunto não tem:
    temperatura mais próxima, modo/ventilação = o primeiro disponível; nada
    serve = comando `failed` com a mensagem. Erro de envio não grava. Conjunto
    em °F escolhe pelo °C convertido. Controle físico usado na mão deixa o MA
    desatualizado.
  - **Qualidade:** acompanha o ponto do transporte (`IrClimate.follow!` no
    `Point#report!` do `remote`): hub fora da rede ou envio que falha =
    pontos do ar indisponíveis; a resposta local do hub devolve o "bom" com o
    último valor.
  - **Modelo fora da biblioteca: aprender botão a botão** (issues#415;
    `IrClimate::Learn`, `Web::DeviceIrLearnsController`). No cadastro do ar
    IR (página do aparelho, abaixo da busca), **"Meu modelo não está na
    lista"** abre o assistente em `/dispositivos/:id/ar-ir/aprender` (técnico
    ou dono, mesma regra do cadastro; sem papel = 404). Volta a abrir pelo
    mesmo lugar ("Abrir o assistente de aprender") para retomar ou refazer. No
    app é a mesma tela pelo `/api/v1/screen` (Mais → Aparelhos → o ar), sem
    tela nativa nova. Transporte = ponto `remote` cujo driver tem `learn`,
    `send_code` e `IR_FORMAT` (hoje Tuya local e Broadlink), sem `case` por marca.
    - **Passo 1, o que o controle tem:** transporte, modos e velocidades do
      ar (os mesmos do `ir_acs`) e a faixa de temperatura de 1 em 1 grau. Vem
      marcado Refrigerar + ventilação Auto + 18 a 26 °C (10 códigos). O total
      (modos × velocidades × temperaturas + 1) aparece antes do primeiro
      código; acima de 60 há um aviso de que demora, sem bloquear.
    - **Passo 2, um código por vez, Desligar primeiro**, depois as combinações
      na ordem modo → ventilação → temperatura. O texto diz como deixar o
      controle ("Refrigerar, Auto, 22 °C"). Aprender = `Points::Command` "learn"
      no ponto do transporte com o nome `ar-ir:<aparelho>:<chave>` → fila
      (`ExecuteCommandJob`) → `learn` do driver → `Remotes`, que entrega o
      código ao aparelho de ar (`IrClimate::Learn.capture`) em vez de virar botão
      do controle. O pedido web só enfileira: a tela recarrega sozinha
      (`ss-reload`, no app o bloco `reload`) até o comando terminar. Estados:
      esperando, recebido, nenhum código ("Aponte o controle e tente de
      novo", o `Remotes::NO_CODE`), hub sem sinal (ponto do transporte
      indisponível) e falha do comando. Botões: Aprender/Tentar de novo,
      Pular, Testar (manda o código aprendido pela fila; quem aperta é a
      pessoa, no próprio ar), Refazer e Voltar; um aprender por vez.
    - **Onde fica:** no endereço do aparelho de ar, `ir_learn` (escolha do
      passo 1, `transport`, `encoding` = `IR_FORMAT` de quem aprendeu,
      `commands` no **formato do JSON de climate do SmartIR** como a
      biblioteca, `skipped`, `pending` e `done`). Sem tabela nova. Trocar o
      transporte por outro formato converte o que já foi aprendido
      (`IrCodes::Convert`). Ao reabrir, vai para o primeiro código que falta;
      refazer troca só aquele código; desmarcar um modo tira ele do ar sem
      apagar o código.
    - **O ar:** com o Desligar aprendido, `ir_codes` = `learned` e
      `ir_transport` = o transporte, e o ar é o mesmo da biblioteca
      (`IrClimate::Driver`, mesmos 4 pontos e widget), concluído ou pela
      metade. Os pontos só oferecem o que tem código (`options` do Modo e da
      Ventilação, mín./máx. da Temperatura; `IrClimate::Learn.sync_points!`,
      que devolve os do mapa ao escolher um conjunto da biblioteca ou tirar o
      conjunto). Combinação sem código = `Points::Command::Error`
      `no_ir_code` (422 na API) antes de criar o `Command`, sem cair na mais
      próxima. Concluir fica bloqueado sem o Desligar, com a explicação.
    - **Limite:** para aprender, o ouvinte Tuya do hub precisa estar desligado
      (o `learn` abre conexão própria e espera o dp 202 por até 20 s).
  - Fora: criar ar IR do zero sobre um hub sem sub-aparelho e mandar os
    códigos aprendidos para a biblioteca aberta.
- **Ar-condicionado IR da Tuya pela nuvem** (recurso para o ar **sem
  conjunto**; `infrared_ac` atrás do `wnykq`,
  issues#402; `Tuya::IrAc`, `Tuya::OpenApi`): a API de compartilhamento
  devolve status e funções vazios para o controle virtual, então o ar vai pela
  **OpenAPI do projeto Tuya IoT**. A pessoa cria o projeto no Tuya IoT
  Platform, liga a conta Smart Life a ele e preenche Access ID, Access Secret
  e região (campos opcionais no formulário da integração Tuya; ficam em
  `credentials`, cifrados; o Secret nunca volta à tela; trocar só eles não
  pede o QR de novo). Pontos do bloco `ir_acs` (Ligado, Modo frio/quente/auto/
  ventilar/secar = 0..4, Temperatura desejada 16–30 °C, Ventilação
  auto/baixa/média/alta = 0..3), com `ir_hub` (o `via` da varredura) e
  `ir_remote` no endereço. Comando: `POST /v2.0/infrareds/{hub}/air-conditioners/{controle}/scenes/command`
  com o estado inteiro (power, mode, temp, wind): o valor novo junto do valor
  atual dos irmãos (sem valor = `default` do mapa); mudar modo, temperatura ou
  vento mantém o power. Leitura (varredura, Sincronizar e a conferência de
  10 min do `Tuya::CloudListener`): só `GET /v2.0/infrareds/{hub}/remotes/{controle}/ac/status`,
  o último estado que a Tuya mandou (comando pelo controle físico não
  aparece). Sem credencial, sem estado ou com erro = pontos indisponíveis; a
  Saúde (`ir_ac_credential`) diz o que falta. Na ponte Matter a Temperatura
  desejada vira termostato e o Ligado, tomada (systemMode pela Alexa fica para
  a parte 2).
- **Spotify** (`SpotifyPlugin`, `Spotify`): OAuth com o app da própria
  pessoa (client id e secret cifrados; retorno genérico
  `/integracoes/oauth/retorno`). Aparelho virtual `spotify:<integração>` com
  ponto `media` (`resume pause next previous volume play_media`; URI
  `spotify:…` ou link `open.spotify.com`), leitura a cada 30 s e token
  renovado sozinho. "Tocar playlist" numa automação = "Comandar ponto" com
  `play_media`. Fora: escolher o aparelho de destino; ligar e mudo (a API não
  tem).

### O que depende de quem instala

- **LG**: aceitar o pedido na TV na primeira leitura (até 1 min); para ligar
  pela rede, "Ligar via Wi-Fi/LAN" na TV. **Samsung**: "Permitir" na TV (30
  s). **Android TV**: modo desenvolvedor, "Depuração de rede" e "Permitir
  depuração? Sempre" (30 s). Chromecast não pede nada.
- **Spotify**: developer.spotify.com/dashboard → Create app → Web API →
  Redirect URI `https://<host>/integracoes/oauth/retorno` → copiar Client ID e
  Secret → Integrações → Spotify → "Entrar com o Spotify". Em "Development
  mode" só as contas cadastradas em User Management entram; controlar exige
  Premium.
- **Broadlink**: aparelho desbloqueado no app Broadlink.
- **Matter**: subir o `matter-server` (perfil) e comissionar pelo código.
- **ESPHome**: a chave `api: encryption: key` do YAML da placa.

## Ecossistema ampliado (integ, 2026-11)

### Ponte Matter (expor) e pontes de exposição

- Registro genérico `Bridges::PLUGINS` (`app/services/bridges.rb`): cada ponte
  descreve os tipos de aparelho em `TYPES` (`applies`, `state`, `commands`).
  A escolha dos pontos fica em `bridge_exposures` (ponto, ponte, nome; ponto
  crítico só com confirmação), tela `/locais/:id/pontes/:ponte` (aba
  "Matter") e API do serviço `GET /api/v1/bridges/:ponte`,
  `PUT …/status` e `POST …/commands` (chave de integração gerada na tela, só
  ler e comandar o local). Comando vindo da ponte tem origem `bridge`.
- `Bridges::MatterBridge`: liga/desliga (luz ou tomada), luz com intensidade,
  luz colorida (hs; liga/desliga pelo ponto irmão), cortina (posição em %,
  invertida para o Matter), termostato (setpoint em °C), fechadura (portão:
  trancar = fechar), abertura, presença, temperatura e umidade.
- Serviço `matter-bridge/` (Node 22 + matter.js 0.17.9). Imagem publicada pelo
  CI em `ghcr.io/minhasuite/minha-automacao-matter-bridge` com as mesmas tags
  da imagem principal. Lê a lista a cada 3 s (`POLL_S`); QR e código aparecem
  na aba. Teste: `cd matter-bridge && npm test` (todos os tipos sobem, eco não
  volta, mudança de fora vira comando, passcode da instalação); o contrato com
  o Rails é o `matter-bridge/fixture.json` (conferido também no RSpec).
- **Ligar pela tela** (issues#117): o Dono toca em **Ligar a ponte** na aba
  Matter. O Rails emite uma `ServiceApiKey` (ler e comandar, todos os locais
  da instalação; local criado depois entra nela) e a manda ao supervisor
  (`POST /system/matter-bridge`), que sobe `minha-automacao-matter-bridge` fora
  do compose: rede do host (mDNS e IPv6, porta 5540), volume
  `<projeto>_matter-bridge-data` (o mesmo do perfil manual: trocar de um para
  o outro não perde o pareamento), `unless-stopped`, teto de 192 MB e
  `MA_URL=http://127.0.0.1:<WEB_PORT>`. A chave não aparece na tela, no flash,
  na auditoria (`matter_bridge.on/off`) nem no log. Desligar apaga o container
  e revoga a chave. Sem `SUPERVISOR_URL` (VPS de demonstração) não há botão.
- **Modo avançado (instalação manual)**: perfil `matter-bridge` do
  `docker-compose.local.yml` (`docker compose --profile matter-bridge up -d
  matter-bridge`) com a chave gerada na aba em `MATTER_BRIDGE_KEY` no `.env`.
  De pé, a aba mostra "Ligada à mão" e o supervisor recusa subir outra (409).
- **Passcode e discriminator próprios**: sorteados na primeira vez e guardados
  em `/data/pairing.json` (0600, no volume). Passcode de 1 a 99999998, fora dos
  proibidos pela especificação (00000000, 11111111…99999999, 12345678,
  87654321) e nunca o 20202021 dos exemplos; discriminator de 0 a 4095.
  `PASSCODE`/`DISCRIMINATOR` no ambiente valem por cima. Os controladores
  pareados ficam no armazenamento do matter.js, que isso não toca: uma ponte
  que já estava pareada com o 20202021 continua pareada, e o código novo só
  vale para parear outro app.
- **Pareamento**: a aba traz o roteiro da Alexa (Dispositivos → + → Matter →
  "Sim" ao logotipo → QR ou código), do Apple Casa (+ → Adicionar Acessório) e
  do Google Home (+ → Dispositivo → Matter), o multi-admin ("Compartilhar com
  outros apps" / "Ativar modo de pareamento" no app que já pareou) e o "Não
  achou?" (mesma rede, sem rede de convidados nem isolamento de Wi-Fi, IPv6 e
  mDNS no roteador, Echo compatível, aviso de aparelho não certificado é
  esperado). **Google**: a ponte é aparelho de teste (VID 0xFFF1); o Google
  Home só aceita depois de cadastrar a integração de teste no Google Home
  Developer Console com a mesma conta.
- **O que passa**: cenas e scripts não passam pela ponte; sirene não tem tipo
  Matter. O portão vira "Fechadura" (`door_lock`) e, como todo ponto crítico,
  nunca vem marcado e só entra com a confirmação (`BridgeExposure#risk_confirmed`).
  Quem aceita cada tipo fica em `ecosystems` no `Bridges::MatterBridge::TYPES`
  (true = aceita, nil = a confirmar no piloto) e aparece na lista da aba.
  Fonte da Alexa: a lista oficial de tipos Matter da Amazon,
  <https://developer.amazon.com/en-US/docs/alexa/smarthome/matter-support.html>.
  A confirmar no piloto (parte 3): umidade na Alexa e no Google, e a Echo com
  ponte (aggregator) de VID de teste.
- **Sugestões e cópia da skill (issues#118, `Bridges::Suggest`, toda ponte)**: "Marcar sugeridos"
  é `?sugerir=1` (o servidor desenha o formulário marcado, nada é gravado; o app usa a mesma tela)
  e soma às marcadas: ponto de aparelho real (fora `Device::INTERNAL_IDS`: Helpers, Scripts e
  Automações), sem risco crítico e fora da skill da Alexa (`alexa_exposed`). O nome vem do salvo,
  senão do `alexa_name`, senão do título do `display_names`, sem repetir ("título contexto").
  O nome publicado (`label`) não se repete na mesma ponte e local, sem caixa nem acento
  (`BridgeExposure.name_key`); registro antigo que não mudou não é revalidado. Ponto da skill
  leva o selo "Já na Alexa (skill)" e o aviso de duplicado. "Copiar da skill da Alexa"
  (`POST .../copiar-da-alexa`, dono do local) expõe os pontos da skill com o `alexa_label`;
  crítico e nome repetido ficam de fora e aparecem no aviso; grava `bridge.copy_from_alexa`.
  Não tira nada da skill.
- **Saúde**: `Health::Checks::Bridges` (chave `bridges`, também no relatório do
  integrador) dá um item por ponte ligada pela tela ou com algo exposto: fora
  do ar (sem situação em `STATUS_TTL`, erro), aguardando pareamento (atenção)
  ou pareada com N controladores (ok).
- **Consumo** (medido em 05/12/2026 na máquina de desenvolvimento, imagem
  `node:22-bookworm-slim` com `--memory=192m --memory-swap=192m`, rede isolada,
  serviço do MA falso): em repouso (nenhum ponto) ~87 MB e ~0,1% de um núcleo;
  com 20 pontos expostos (fixture × 2) ~97 MB e ~0,1% de um núcleo (média de
  60 s, `POLL_S=3`). Cabe nos ~150 MB sem ajuste de `--max-old-space-size`. O
  teto de 192 MB vale no container do supervisor e no serviço do compose. A
  medição no hdx-ma, com a Echo real, é do card de validação no piloto (parte 3),
  que atualiza este parágrafo.

#### Grupos da Alexa (issues#305)

"Alexa, ligue a luz" só acerta o cômodo quando a Echo e a luz estão no mesmo
grupo da Alexa. A página **Grupos** da integração Alexa
(`/integracoes/:id/grupos-alexa`, botão no card da integração; só o **dono do
local**, na web e no app pelo AppScreen) monta esses grupos a partir das áreas.

- **O que sincroniza** (`Alexa::GroupsSync`): cada área do local com ponto
  exposto na ponte Matter ou com Echo da integração vira um grupo com o mesmo
  nome; cada ponto exposto entra no grupo da área dele (`Point#effective_area_id`:
  a do ponto ou, sem ela, a do aparelho) e cada Echo (aparelho `alexa` com o
  ponto `speaker`) no da área do aparelho. Quem trocou de área sai do grupo
  antigo e entra no novo. Grupo que já existe com o mesmo nome (sem caixa nem
  acento, `BridgeExposure.name_key`) é reusado; o que falta é criado. Área
  renomeada renomeia o grupo vinculado; se já há outro grupo com o nome novo,
  não renomeia e a prévia mostra o conflito. Área sem nada para pôr não vira
  grupo.
- **Como acha o aparelho**: a ponte publica `serialNumber`/`uniqueId` =
  `String(point.id).slice(0, 32)` (`matter-bridge/index.js`); o MA procura esse
  valor nos detalhes do aparelho na conta (`additionalApplianceDetails`). A Echo
  pelo número de série (`alexaDeviceIdentifierList`). Ponto que a Alexa ainda não
  achou (ponte não pareada, falta "descobrir dispositivos") fica de fora como
  "não achado na Alexa"; ponto ou Echo sem área, como "sem área".
- **Vínculo**: `integration.settings["groups"]` = `{area_id => {id, name,
  created_by_ma}}` (jsonb, sem migration); a última vez em `groups_sync`
  (hora, origem, contagens ou o erro) e a automática em `groups_auto`.
- **O que nunca faz**: apagar grupo que não criou; tirar de um grupo aparelho
  que não é dele (só sai endpoint da ponte com o id de um ponto deste local ou
  Echo desta integração); mexer em grupo que não está vinculado. Grupo **criado
  pelo MA** que ficou sem nenhum membro (nem manual) é apagado e sai do vínculo;
  grupo reusado que ficou vazio só é solto (continua na Alexa).
- **Prévia e aplicar**: "Ver prévia" só lê a conta (nada gravado) e lista o que
  vai criar, renomear, apagar, pôr e tirar, os conflitos e o que ficou de fora.
  "Sincronizar agora" (com confirmação) leva o digest da prévia ao
  `AlexaGroupsSyncJob` (fila lenta); se a conta ou as áreas mudaram, não aplica e
  pede a prévia de novo. Aplicar grava o `AuditEvent` `alexa.groups_sync` (só
  contagens), `integration.ok!` no sucesso e `error!` no erro, salvo recusa
  passageira (`Transient.retryable?`). Local em sombra: a prévia funciona e a
  escrita é segurada (`Shadow.block!`).
- **Automática**: chave na mesma tela, **desligada por padrão** (o dono liga
  depois de conferir a primeira prévia). Ligada, criar/renomear/apagar área,
  trocar a área de ponto ou aparelho, expor ou tirar ponto da ponte Matter e a
  varredura das Echo chamam `Alexa::GroupsSync.touch` (debounce de 60 s por
  local) → job. Não roda com a conta com erro de credencial nem com a ponte
  Matter desligada. Ritmo por conta pelo `Alexa::Throttle`; 429/5xx volta para a
  fila depois do Retry-After.
- **API não oficial**: a mesma do app Alexa que o alexa-remote e o alexapy usam
  (`GET /api/phoenix` para os aparelhos, `GET/POST /api/phoenix/group`,
  `PUT/DELETE /api/phoenix/group/<id>`), sem documentação: o caminho e o formato
  podem mudar sem aviso, e aí a prévia mostra o erro. Os specs
  (`spec/services/alexa_groups_sync_spec.rb`, fixtures `alexa_phoenix.json` e
  `alexa_groups.json`) usam só WebMock; nunca chamam a Amazon.
- **Fora (parte 2)**: renomear na Alexa o aparelho da ponte quando o nome muda
  no MA (a Alexa guarda o nome do pareamento).

#### Validado com Echo (issues#119, piloto da casa, 13 a 18/12/2026)

- **Ambiente**: servidor da casa (hdx-ma) na `v0.9.5-beta.51`, ponte ligada pelo
  botão **Ligar a ponte** (container `minha-automacao-matter-bridge`, matter.js
  0.17.9), Echo 4ª e 5ª geração. Um ponto exposto: um interruptor Zigbee de luz
  (risco normal) como `on_off_light`.
- **Pareamento**: app Alexa → Dispositivos → + → Matter → código da aba. Do
  primeiro contato (sessão PASE) ao "Commissioned" ~40 s, sem erro. A Alexa
  aceitou a ponte com VID de teste (aggregator) e entrou como a fabric
  "Alexa-1" (vendor 0x1217); as outras Echo da casa abrem sessão nela sozinhas.
- **Comando**: liga/desliga pela voz e pelo app Alexa viram `Command` com origem
  `bridge` e status `confirmed`; mudar a luz no painel do MA aparece no app
  Alexa. A única falha do piloto foi do Zigbee (o interruptor não respondeu em
  10 s), não da ponte: o `Command` fica `failed` com o motivo, como qualquer
  outro comando. Repetir um "desligar" com a luz já desligada não gera comando
  (o atributo Matter não muda), o que é o esperado.
- **Reinício**: `docker restart minha-automacao-matter-bridge` (o container é do
  supervisor, fora do compose: `docker compose restart` não o alcança) volta com
  o pareamento do volume ("restoring resumption record ... Alexa-1") e a Echo
  segue comandando sem parear de novo.
- **Nome** (regra desde issues#306): a Alexa guarda o nome do momento do
  pareamento e não relê o `nodeLabel`. Por isso, quando o nome publicado muda no
  MA (`BridgeExposure#label`: o nome da exposição na aba Matter ou, sem ele, o
  nome do ponto pela web ou por `PATCH /api/v1/points/:id`), o MA renomeia o
  aparelho na Alexa pela sessão da conta (`Alexa::BridgeRename`):
  - **Quando**: só a mudança do nome no MA dispara (callback `after_update_commit`
    da exposição e do ponto). Salvar sem trocar, criar ou tirar a exposição,
    sincronizar grupos, varrer integrações e jobs recorrentes nunca comparam nem
    reenviam o nome: um nome dado depois no app Alexa não é desfeito.
  - **Como**: `AlexaBridgeRenameJob` (fila lenta) lê o nome atual na hora (várias
    trocas seguidas mandam só o último; o que já foi aceito não sai de novo), corta
    em 32 caracteres como o `nodeLabel`, acha o aparelho casado como nos grupos
    (`serialNumber`/`uniqueId` = id do ponto, `GroupsSync.bridge_serial`, só
    leitura em `GET /api/phoenix`) e manda `PUT /api/phoenix/appliance/<applianceId>`
    com `{applianceId, entityId, friendlyName}` (`Alexa::Client#rename_appliance`;
    API não oficial, **caminho e corpo a confirmar no piloto**). Ritmo pelo
    `Alexa::Throttle`; 401/403 renova a sessão uma vez; 429/5xx tentam de novo pelo
    `Transient` (5 s, 30 s, 2 min ou o Retry-After); 400/404 (caminho mudou) é erro
    sem nova tentativa.
  - **Sem chamada**: sem conta Alexa no local, conta com erro de credencial ou
    aparelho que a Alexa ainda não achou (ponte não pareada, falta "descobrir
    dispositivos"). Local ou instalação em sombra: segura (`Shadow.block!` dentro
    de `Shadow.for_site`, fica um `ShadowAction` `blocked`).
  - **Na tela**: a aba Matter (web e app pelo AppScreen) mostra por ponto
    "Atualizando o nome na Alexa", "Nome atualizado na Alexa" ou "Não deu para
    renomear na Alexa: renomeie no app Alexa" com o motivo curto. Situação em
    `bridge_exposures.alexa_name` (`{status: pending|ok|error|manual, sent,
    reason, at}`; nunca cookie, token nem corpo da resposta).
  - **Quando falha**: o nome no MA fica (nada é desfeito); renomeie à mão no app
    Alexa (Dispositivos → o aparelho → engrenagem → Editar nome). Se o erro for
    "A Alexa respondeu 404/400", o caminho não oficial mudou: conferir no piloto e
    trocar só o `rename_appliance`. Google Home e Apple Casa não têm sessão de conta
    no MA: lá o nome continua sendo trocado no app deles.
- **Consumo no hdx-ma**: ~85 MB de 192 MB e ~2% de um núcleo com um ponto
  exposto; a temperatura não mudou de faixa.
- **Não testado com a Echo**: intensidade, cor, cortina, termostato, fechadura,
  sensores (abertura, presença, temperatura, umidade); seguem como estão em
  `ecosystems` no `Bridges::MatterBridge::TYPES`. Também não foi testado o
  Google Home nem o Apple Casa.
- **A confirmar no piloto (issues#403)**: ligar, desligar e trocar o modo do ar
  pelo termostato da ponte (`systemMode`, regra em "Ar-condicionado", no
  Ecossistema 2): "Alexa, desligue o ar", "Alexa, ponha o ar no aquecer" e se a
  Alexa mostra o ar desligado como desligado. Coberto só por spec
  (`integ_bridges_spec.rb`) e pelo `matter-bridge/test.js`.
- **Na casa** a Alexa vai pela skill Smart Home (decisão de 05/12): o mesmo
  ponto na ponte e na skill aparece duas vezes na Alexa com o mesmo nome. Depois
  da validação, descomissionar (tirar o ponto da ponte, remover a ponte no app
  Alexa e desligar pela aba) ou manter só o que não está na skill.

### Câmeras com IA (capacidade `detection`)

- Capacidade genérica `detection` (json, só leitura, conta a cada aviso como
  `event`): `{kind (person/vehicle/animal/package/face/other), label, score
  0–100, zones, id, at, clip?}` (`Detections`). Gatilho "Câmera detectou"
  (`DetectionTrigger`: tipo, zona, confiança mínima). No "Avisar", o campo
  câmera aceita o ponto de detecção: o quadro vem do plugin
  (`Plugin.snapshot(point)` → `Integrations.snapshot`), também em
  `GET /api/v1/points/:id/snapshot`.
- **Frigate** (`FrigatePlugin`, `Frigate`): `/api/config` → um aparelho por
  câmera (detecção + "Pessoa/Veículo… na câmera"); eventos pela API (10 s) e,
  com broker, MQTT `<tópico>/events` e `<tópico>/<câmera>/<rótulo>`
  (`Mqtt::Listener::DISCOVERY`). Quadro com caixa e link do clipe.
- **Reolink** (`ReolinkPlugin`, `Reolink`): `/api.cgi` com token; um aparelho
  por canal; `GetAiState` (pessoa, veículo, animal) e `GetMdState` a cada 5 s;
  quadro pelo `Snap`.
- **UniFi Protect** (`UnifiProtectPlugin`, `UnifiProtect`): usuário local do
  console, cookie + CSRF; `bootstrap`, eventos `smartDetectZone` e
  `/cameras/:id/snapshot`.

### Luz e casa, energia

- **Philips Hue** (`HuePlugin`, `Drivers::Hue`): API v2 local, pareamento pelo
  botão (chave cifrada), mDNS `_hue._tcp`; luz (liga, brilho, cor xy ↔ hs),
  movimento e temperatura; leitura a cada 15 s.
- **WLED** (`WledPlugin`, `Drivers::Wled`): JSON API, mDNS `_wled._tcp`; liga,
  brilho 0–255, cor e efeito.
- **Etiquetas e-ink (OpenEPaperLink)** (`OpenEpaperLinkPlugin`, `Drivers::OpenEpaperLink`, issues#317):
  um access point OpenEPaperLink (IP no formulário comum da rede) com várias etiquetas de gôndola. Diferente dos
  outros da rede, o `inventory` traz **uma entrada por etiqueta** (`GET /get_db`, todas as páginas; `external_id`
  = MAC; nome = alias do AP ou o MAC; tipo e tamanho por `GET /tagtypes/<hwType>.json`, senão a tabela do driver;
  resolução em `address.width`/`height`). Pontos: Nome, Preço e Preço antigo (`text`, `set`), Promoção (`onoff`),
  Aplicada (`onoff` só leitura, rótulos "Aplicada"/"Aguardando a etiqueta" e a hora pelo `address.show_changed_at`)
  e Bateria (V, só se o AP informar `batteryMv`); Reenviar (`command`, `press` → `POST /tag_cmd` `cmd=refresh`).
  Comando grava o valor (o AP precisa responder) e agenda o redesenho (`OpenEpaperLinkRedrawJob`, espera de 2 s,
  um por etiqueta na fila: comandos seguidos viram uma imagem só). A imagem é desenhada no servidor
  (`Drivers::OpenEpaperLink::Picture`, ruby-vips + DejaVu Sans Bold, já na imagem de produção) na resolução da
  etiqueta, com cada pixel em branco, preto ou na cor de destaque da `colortable` do tipo (máscara suavizada
  cortada em 50%, sem cinza), e vai por `POST /imgupload` (multipart `mac`, `dither=0`, `file` = JPEG qualidade 100
  sem subamostragem). As fontes do próprio AP (desenho por `/jsonupload`) não servem: `bahnschrift70` só tem
  dígitos, ponto e sinal, e nenhuma tem "R$", vírgula ou acento (conferido no AP 3.04 em 21/12/2026). Leitura a
  cada 60 s (`GET /get_db?mac=`): Aplicada = sem `pending` **e** recebida depois do envio (`updatelast` ≥ hora do
  envio ou `updatecount` maior que no envio; AP que reinicia zera o `pending` sem entregar); `lastseen` → visto
  por último; sem ser vista há mais de `address.offline_after_s` (3600) ou AP sem resposta = fora. Preço vindo de
  fora: `docs/api-integracoes.md`. Tela **Etiquetas** (`/etiquetas`, `Web::EPaperTagsController` + `EPaperTags`,
  issues#333): todas as etiquetas do local com prévia (PNG do `Picture` pelo Rails, cache pelos valores), situação
  (Sem sinal > Aguardando a etiqueta > Aplicada), bateria (alerta abaixo de `LOW_BATTERY_V` = 2,6 V), preço, preço
  antigo e promoção editáveis na linha (um comando por campo alterado; o debounce faz um envio) e Reenviar; entra
  no menu lateral, também no modo cliente, quando há AP num local visível. API `/api/v1/e_paper_tags`; no app pela
  `/screen` (sem tela nativa).
- **Yeelight** (`YeelightPlugin`, `Drivers::Yeelight`): TCP 55443 (Controle
  pela LAN); liga, brilho e cor.
- **SwitchBot** (`SwitchbotPlugin`, `Drivers::Switchbot`): API de nuvem v1.1
  assinada (token e segredo do usuário); tipos → pontos pelo
  `config/device_maps/switchbot.yml` (bot, tomada, cortina, termo-higrômetro,
  movimento, abertura, lâmpada, fechadura); leitura a cada 5 min.
- **Shelly EM** Gen2+ (Pro 3EM, Pro EM, EM Gen3): componentes `em`, `emdata`,
  `em1` e `em1data` no `shelly.yml` (só dado).
- `LanHttp`: HTTP comum dos aparelhos da rede (JSON, timeout curto, 401/403 =
  Reconfigurar, `insecure` para certificado próprio). `LanPlugin.plain`:
  campos às claras no formulário (usuário).

### Ficou de fora (próximas)

Tempo real da Hue (SSE; hoje leitura a cada 15 s), descoberta SSDP da
Yeelight, Deye/Solarman e SolarEdge/Fronius pela nuvem; no app Flutter, a
capacidade `detection` aparece como texto genérico. (Ar-condicionado,
SunSpec, Growatt, Dirigera, Sonos, Govee, Z-Wave JS e proxy Bluetooth
entraram no integ2, abaixo.)

## Ecossistema 2 (integ2, 2026-11)

Tudo como plugin de `Integrations::PLUGINS` + driver em `Drivers::REGISTRY`
(e `Polling::DEVICES`); mapas em `config/device_maps/`. Spec:
`spec/services/integ2_spec.rb` (respostas gravadas e aparelhos de mentira em
127.0.0.1, AC falso por `stub_const`) e `spec/requests/integ2_spec.rb`.
`Drivers.refresh(integração)` lê os aparelhos logo depois da adoção.

### Ar-condicionado (capacidade `climate`)

- Base `Drivers::Climate` + `config/device_maps/climate.yml`: todo AC ganha os
  mesmos pontos (Liga/desliga, Temperatura alvo em °C — vira termostato na
  Alexa e na ponte Matter —, Modo, Ventilação, Temperatura ambiente) e o
  resumo `climate` (json, só leitura: `{power, target, mode, fan, current}`).
  O fabricante só lê o estado e grava um campo; os códigos de modo e
  ventilação de cada um ficam em `vendors` do mapa. Fabricante novo = bloco no
  mapa + subclasse com `vendor`, `read` e `write`.
- **Daikin** (`DaikinPlugin`): adaptador BRP069/BRP072, HTTP local
  (`get_control_info`/`set_control_info`; o set leva o controle inteiro e, ao
  trocar o modo, a temperatura guardada daquele modo).
- **Midea** (`MideaPlugin`, `Midea::Session`): protocolo local V3 na TCP 6444
  (aperto de mão com token + chave → chave da sessão; envelope 0x8370
  AES-CBC/SHA-256, pacote 0x5A5A AES-ECB/MD5, quadro 0xAA com CRC-8). Id,
  token e chave saem uma vez da conta com o `msmart-ng discover`; token e
  chave cifrados. O comando 0x40 grava o estado inteiro.
- **LG ThinQ** (`LgThinqPlugin`): API oficial ThinQ Connect (região Américas),
  token de acesso pessoal (PAT) cifrado, país em `x-country`. Só os
  `DEVICE_AIR_CONDITIONER` da conta; o comando grava o pedido sem reler.
- **Liga/desliga e modo pela ponte Matter** (issues#403): o termostato da ponte
  (a Temperatura alvo exposta na aba Matter) também leva o `systemMode` do ar,
  lido dos pontos irmãos **Liga/desliga** e **Modo** do mesmo aparelho. O Modo é
  o enum com `address.field == "mode"` (base `climate`) ou, sem ele, o enum cujas
  opções têm um rótulo de modo (o ar IR da Tuya); a Ventilação nunca é lida como
  modo. A regra fica em `Bridges::MatterBridge::SYSTEM_MODES`, pelos rótulos,
  sem código por fabricante:

  | Modo no MA | systemMode (Matter) | Na Alexa |
  |---|---|---|
  | ar desligado (qualquer modo) | 0 Off | desligado |
  | Refrigerar (frio, cool) | 3 Cool | refrigerar |
  | Aquecer (quente, heat) | 4 Heat | aquecer |
  | Ventilar (ventilar, fan) | 7 Fan only | ventilar |
  | Desumidificar (secar, dry) | 8 Dry | desumidificar |
  | Automático, modo sem rótulo conhecido ou vazio | 3 Cool | refrigerar |

  - **Comando**: 0 desliga (nada se já desligado); 3/4/7/8 liga se estiver
    desligado e põe o Modo com a opção do aparelho para aquele modo, só se
    mudar (dois `Command` com origem `bridge`, na ordem liga → modo).
  - **Automático não se escolhe pela Alexa**: o endpoint não tem a feature
    AutoMode do Matter (ela exige folga entre os setpoints de aquecer e
    refrigerar, e o MA manda os dois iguais). Automático aparece como
    Refrigerar, e o systemMode 1 (Auto) vindo de fora é ignorado.
  - **Modo que o ar não tem** (não está nas opções do Modo do aparelho) é
    ignorado, sem erro: o MA não manda nada.
  - **Sem Liga/desliga ou sem Modo** no aparelho, o termostato fica como antes
    (sem `systemMode` no estado; o padrão 3 do `matter-bridge/index.js`).
  - **Ar duas vezes na Alexa**: o Liga/desliga do ar continua podendo ser
    exposto também como tomada (`on_off_plug`) na aba Matter. Com as duas
    exposições ligadas, a Alexa mostra o ar duas vezes; para ligar e desligar
    pelo termostato, basta expor a Temperatura alvo.

### Solar (alimenta os painéis de energia)

- **SunSpec / Modbus TCP** (`SunspecPlugin`, `Modbus`, `Drivers::Sunspec`):
  acha "SunS" (40000, 0 ou 50000), lê o modelo comum (fabricante, modelo,
  série) e o do inversor (101–103) com fator de escala: potência (W),
  energia gerada (kWh, `total_increasing`), tensão, frequência, potência CC,
  temperatura e estado. Só leitura (função 3).
- **Growatt** (`GrowattPlugin`): OpenAPI v1 com o token da conta; cada usina
  vira aparelho com potência, energia do dia e total (a cada 5 min).
- A potência entra direto no papel "Geração solar" do painel de energia
  (`EnergyFlowWidget`/`EnergyPreset`).

### Casa e mídia

- **IKEA Dirigera** (`DirigeraPlugin`): API local HTTPS 8443; pareamento OAuth
  PKCE em dois passos com o botão de ação (token cifrado); tipos → pontos por
  `config/device_maps/dirigera.yml` (luz, tomada com medição, persiana,
  purificador, sensores de ambiente, movimento, abertura e vazamento);
  comando por `PATCH /v1/devices/:id`.
- **Sonos** (`SonosPlugin`, `Drivers::Sonos < MediaLan`): UPnP/SOAP na 1400,
  mDNS `_sonos._tcp`; ponto `media` comum (o que toca, volume, mudo; tocar,
  pausar, avançar, voltar, volume e tocar um endereço).
- **Govee** (`GoveePlugin`): API LAN por UDP (scan multicast na 4001,
  respostas na 4002, comandos na 4003); "Procurar na rede" pelo scan próprio;
  liga, brilho e cor.

### Z-Wave JS e Bluetooth

- **Z-Wave JS** (`ZwaveJsPlugin`, `ZwaveJs::Client`): cliente do
  zwave-js-server pelo WebSocket (`set_api_schema`, `start_listening`,
  `node.set_value`). Valores → pontos por classe de comando em
  `config/device_maps/zwave.yml` (relé, dimmer, sensor binário, sensor
  multinível, medidor, setpoint de termostato, bateria). Inclusão de nós
  continua no Z-Wave JS UI.
- **Proxy Bluetooth** (`BleProxyPlugin`, `Drivers::BleProxy`, `Ble`): a placa
  ESPHome com `bluetooth_proxy` repassa os anúncios crus (assinatura 66 →
  mensagens 93) pela API nativa (com Noise). Decodificadores em `Ble::DECODERS`:
  BTHome v2 sem criptografia, termômetros Xiaomi pvvx e ATC1441, Govee
  H5072/H5075. A varredura ouve 10 s; a leitura ouve até 30 s e atualiza
  todos os sensores vistos.

### Limites conhecidos (integ2)

- Todos conferidos só contra respostas gravadas/aparelhos de mentira, não
  contra aparelho ou conta real. O protocolo Midea foi escrito a partir do
  msmart-ng (V2 e descoberta UDP 6445 ficaram de fora).
- Sem tempo real: AC a cada 1–2 min, Dirigera/Govee a cada 30 s, Z-Wave a cada
  5 min (sem ouvinte de eventos), Bluetooth a cada 5 min.
- BTHome cifrado, Xiaomi MiBeacon (cifrado) e a classe Notification do Z-Wave
  (sensores de movimento novos) não são lidos ainda.
- Govee: o estado volta na UDP 4002 do servidor (rede `host`); dois pedidos
  ao mesmo tempo dividem a porta.

## Protocolos e ecossistemas (ondaC1, 2026-11)

Paridade com o grupo 5 do HA. Tudo por registro, com spec de plugin falso.

- **Tela "Gerenciar" da integração** (`Plugin.panel?`, `panel_locals`,
  `panel_action`, `panel_refresh`): partial `web/integrations/panels/_<key>`
  ou a genérica (`stats`, `rows`, `actions`). Rotas
  `/integracoes/:id/gerenciar` e `/integracoes/:id/gerenciar/:acao`.
- **Z-Wave JS completo**: inclusão S2 (concede as classes pedidas, PIN do
  DSK), só S2, sem segurança, SmartStart pelo QR, exclusão, refazer rotas,
  remover nó com falha, reentrevistar, mapa da rede pelos vizinhos, valores
  em tempo real (`ZwaveJs::Listener`, `ZWAVE_LISTENER=off` desliga),
  Notification CC (113) e Central Scene (91) no `zwave.yml`, firmware pelo ar
  (`Firmware::Providers::ZwaveJs`). A inclusão corre no worker; a tela fala
  com ele pelo cache (`ZwaveJs::Inclusion`).
- **Bluetooth**: formatos em `Ble::PARSERS` (BTHome com e sem chave,
  Xiaomi MiBeacon com bindkey, pvvx, ATC, Govee, iBeacon, Oral-B). Adaptador
  do servidor: `bin/ble-scan` (HCI cru, escuta passiva) no serviço
  `ble-scanner` (perfil `bluetooth`) → `POST /api/v1/bluetooth/advertisements`
  (chave `write` gerada no Gerenciar) → `Ble::Hub` em tempo real. Chaves
  "MAC=chave" nos segredos (proxy ESPHome e adaptador).
- **Matter**: Gerenciar com servidor, comissionar pela rede ou pelo
  Bluetooth do servidor, Wi-Fi e Thread para comissionar, compartilhar
  (multi-admin, QR e código por 3 min, fabrics do nó), reentrevistar,
  remover; firmware pela DCL (`Firmware::Providers::Matter`). Pelo Bluetooth
  do celular: onda D (app).
- **Thread**: integração do OpenThread Border Router (REST 8081, serviço
  `otbr`, perfil `thread`): papel, rede, dataset cifrado, formar rede,
  importar dataset, rede preferida e credenciais para o Matter.
- **MQTT discovery do HA**: `homeassistant/<componente>/…/config` e o
  formato de aparelho (`cmps`), componentes em
  `Mqtt::HaDiscovery::COMPONENTS`, templates Jinja, disponibilidade, birth
  message; zigbee2mqtt e Tasmota não duplicam.
- **HomeKit**: ponte para o app Casa (`Bridges::HomekitBridge` + serviço
  `homekit-bridge/` com hap-nodejs, perfil `homekit`) e controlador nativo
  em Ruby (`Hap::Client`, integração "HomeKit (aparelhos)", mapa
  `homekit.yml`).
- **Google Home cloud-to-cloud**: `POST /google/smart_home`, traits em
  `GoogleHome::Traits`, OAuth comum (`OauthClients`), HomeGraph pela conta
  de serviço, estado aos ecossistemas por `StateReport::REPORTERS`. Passo a
  passo do dono em `docs/google-home.md`.


## Integrações dos aplicativos (apps, 11/2026)

Plugins para os apps do catálogo (`config/apps/*.yml` com `connect`); todos
`SchemaPlugin` (formulário gerado, sem partial própria). Spec:
`spec/services/apps_onda_spec.rb`.

| Plugin | O que faz |
|---|---|
| `speedtest_tracker` | `GET /api/v1/results/latest` (token Bearer do Speedtest Tracker): download/upload (Mbit/s, de `*_bits` ou bytes/s), latência e `last_test` (`datetime`). Leitura a cada 10 min; quem mede é o app. |
| `adguard` (já existia) | Proteção e filtros como chaves; consultas, bloqueadas e %. "Pausar" = comandar o ponto Proteção. |
| `ntfy` | Mensageiro (`send_message`): canal `messenger:<id>`. Detalhes em `docs/push.md`. |
| `double_take` | Um aparelho por pessoa ("Rosto: Nome"), pontos `seen` (movimento/ocupação com `hold_s`, rastreador `Face`), `camera` e `last` (evento). Lido pelo descobridor MQTT `::DoubleTake` (`<tópico>/matches/<nome>`), que também dispara o evento `face_recognized` ({name, camera, confidence, zones}). |
| `owntracks` | `GET /api/0/last` do Recorder; um aparelho por usuário/celular com "Presença" (`text`, `device_class: location`, valor = zona) e bateria. Coordenada só nos atributos e apagada pelo `tick` depois de `location_keep_h`. |
| `espresense` | Aparelhos listados (`id = nome`) com "Cômodo atual" (rastreador `Room`) e distância; cômodos listados com "Ocupado". Descobridor `::Espresense` (`<tópico>/devices/<id>/<cômodo>` e `<tópico>/companion/<id>`), estado em memória, banco só quando o cômodo muda; a leitura de 60 s tira quem sumiu (`not_home`). |
| `influxdb` (mudou) | Exportação **em lote pelo relógio** (`tick` a cada minuto): lê as `readings` novas desde `settings.exported_at`, até 5000 linhas por pedido; saiu do `StateReport` (nenhuma tarefa por leitura). Falhou = cursor parado, atraso máximo de 1 dia. |
| `grafana` | Conectar cria/atualiza pela API a fonte de dados `minha-automacao` (InfluxDB Flux, token cifrado no Grafana) e o painel "Minha Automação" (°C, %, W, Mbit/s). |

Descobridor MQTT novo = módulo com `topics`/`handles?`/`handle` + nome em
`Mqtt::Listener::DISCOVERY` (aqui: `DoubleTake`, `Espresense`).

## Meu Gestor: alerta vira chamado de manutenção (issues#319, 12/2026)

Plugin `Integrations::MeuGestorPlugin` (`meu_gestor`). Liga o MA da loja ao fluxo **Manutenção** do Meu Gestor: o
alerta escolhido abre um chamado lá, com o responsável e o prazo da fase Aberto do fluxo (quem decide é o Gestor; o MA
não escolhe responsável).

**Como conectar** (web, Integrações do local; só o **Dono** da instalação conecta, edita e desconecta — o técnico com
`:manage` no local recebe "Só o dono pode fazer isso."):

1. No Meu Gestor, adote o fluxo pronto "Manutenção" (Fluxos › Novo fluxo) e crie uma chave em Configurações ›
   Integrações com a permissão "Abrir chamado de manutenção" (`maintenance:write`; ela não lê nem mexe em outros cards).
2. No MA, Integrações › Meu Gestor: endereço https do Gestor e a chave. Conectar testa a leitura
   (`GET /api/v1/maintenance_calls/status`) e mostra o erro legível (chave recusada, sem a permissão, fluxo não adotado).
   A chave fica cifrada em `credentials` e nunca volta para tela, flash, log ou trilha; no editar, campo vazio mantém a
   guardada. Ao conectar, a integração ganha um `instance_ref` (UUID) próprio.
3. Na regra de alerta, ligue **"Abrir chamado no Meu Gestor"** (`alert_rules.maintenance_call`, desligada por padrão;
   só aparece com a integração conectada no local; também pela API `/api/v1/alert_rules`).

**O que envia** (`MeuGestorCallJob`, à parte do aviso: Gestor fora do ar nunca atrasa nem cala o push do alerta):

- Alerta aberto → `POST /api/v1/maintenance_calls` com `ref` = `ma:<instance_ref>:<id do alerta>` (sempre no corpo;
  o Gestor dedupe por ela, então reenvio não duplica), título = nome da regra, texto = o do aviso (`body_for`), local
  (local · área), aparelho (aparelho · ponto), gravidade (`info|warning|critical`) e a hora de abertura no fuso do local.
- Ciente → `POST /api/v1/maintenance_calls/events` `{ref, event: "ack", by: <nome>}`: o Gestor põe o chamado em
  "Em andamento" (só se estiver em Aberto) e comenta quem deu ciente. Na regra sem `auto_resolve` o ciente também
  fecha o alerta: vai só o ciente.
- Encerrado sem ciente no mesmo update (a condição normalizou, a regra foi desligada) → `event: "resolved"`: o Gestor
  só comenta "Alerta encerrado no Minha Automação".
- Nada mais sai: nenhum dado do Gestor fica aqui além do nome da empresa (mostrado na integração).

**Falhas:** saída pelo `SafeHttp` (bloqueio de endereço interno, sem seguir redirect para outro host com a chave).
Nova tentativa só pelo `Transient` (conexão que nem abriu, 429/502/503/504; 5 s, 30 s, 2 min). Recusa 4xx não repete e
marca a integração "Com erro" (`last_error` com a mensagem nossa, sem o corpo da resposta nem a chave); evento de um
chamado que o Gestor não conhece (404) só não repete.

**Sombra:** local ou instalação em sombra não envia (`Shadow.for_site` + `Shadow.block!`; vira "teria feito" no
relatório da sombra).

**A volta: chamado concluído ou cancelado fecha o alerta** (issues#327). O MA roda na casa e não recebe chamada de
fora, então é ele que pergunta: o `MeuGestorLookupJob` (`config/recurring.yml`, a cada 5 min) percorre os locais com a
integração conectada e, se houver alerta ativo de regra com "Abrir chamado no Meu Gestor", manda as refs pela mesma
chave em `POST /api/v1/maintenance_calls/lookup { refs: [...] }` (lotes de até 100; sem alerta elegível não chama o
Gestor). O Gestor responde a situação de cada chamado que conhece (`closed`, `outcome` done|cancelled pela kind da
fase, `closed_by`).

- **Fecha:** chamado concluído ou cancelado. Alerta sem ciente ganha o ciente e o fechamento juntos (`acked_at` =
  `resolved_at`, sem `acked_by`); alerta que já tinha ciente aqui (regra com `auto_resolve`) mantém quem deu ciente e
  só fecha. Fecha mesmo com `auto_resolve`. Grava a origem em `alerts.closed_source = "meu_gestor"`,
  `closed_outcome` (done|cancelled) e `closed_by_name` (quem concluiu ou cancelou lá; vazio se foi automação). O
  escalonamento para (o `AlertStepJob` pendente não avisa alerta com ciente ou fechado).
- **Não fecha:** chamado ainda aberto (Aberto, Em andamento) ou que o Gestor não conhece; alerta que alguém fechou
  aqui durante a consulta (só atualiza o que continua aberto na hora).
- **Sem eco:** o fechamento vindo do Gestor não devolve `ack` nem `resolved` (o callback do `Alert` olha o
  `closed_source`); o ciente manual aqui continua mandando `ack`. Os gatilhos de automação "alerta: ciente" e
  "alerta: fechou" disparam normalmente.
- **Onde aparece:** a central de alertas mostra "Fechado pelo Meu Gestor (concluído por Fulano)" ou "(cancelado)",
  além do "ciente por" de quem deu ciente aqui; no Diário, o Meu Gestor é o autor do ciente e do fechamento que vieram
  de lá; a API (`/api/v1/alerts`) traz os três campos. O app mostra o alerta como ciente e fechado, sem a origem.
- **O problema continua:** se o ponto segue fora do normal depois de concluído, a regra abre um **alerta novo** na
  próxima leitura (como no ciente manual de uma regra sem `auto_resolve`), e ele abre um **chamado novo** no Gestor.
  O chamado antigo não reabre.
- **Falhas:** Gestor fora do ar, conexão, 429 ou 5xx não marcam erro nem reenfileiram: tenta no próximo ciclo. 401,
  403 e 404 (fluxo não adotado) marcam a integração "Com erro" com a mensagem nossa (sem o corpo nem a chave); a
  consulta que dá certo volta para "OK". Um local com erro não impede os outros.
- **Sombra:** local ou instalação em sombra não consulta (nem registra "teria feito", para não encher o relatório a
  cada 5 min).

## Meu Gestor: movimento da loja (issues#325, 12/2026)

Plugin `Integrations::MeuGestorTrafficPlugin` (`meu_gestor_traffic`), à parte do dos chamados. A câmera da porta conta
as entradas e o Meu Gestor mostra as entradas por hora em Equipe › Movimento da loja.

**Como ligar** (técnico ou dono do local): no Meu Gestor, crie a chave em Configurações › Integrações com a permissão
"Enviar o movimento da loja" (`foot_traffic:write`). Aqui, em Integrações › Meu Gestor · Movimento da loja, o endereço já
vem preenchido; cole a chave e conecte. A tela seguinte lista as lojas do Gestor (sem loja cadastrada lá: "Cadastre a
loja no Meu Gestor") e os pontos que contam: cruzamento de linha (ONVIF), pessoa (ONVIF ou o "Pessoa · <câmera>" do DVR)
ou um helper Contador. Movimento comum também serve, com o aviso de que a contagem fica inflada. Sem loja, nada sai.

**Contagem:** cada subida falso → verdadeiro conta 1 (no contador, o incremento); valor que volta com a conexão não
conta. Fica no banco (`foot_traffic_hours`, por integração e hora), sobrevive a reinício e entra no Zerar e no exportar.

**Envio:** aos 3 min de cada hora, as horas fechadas das últimas 48 h, uma por hora (zero inclusive), com `starts_at`
no fuso do local. Sem internet, o envio seguinte manda desde o último que deu certo, até 7 dias, em lotes de 200.
Falha fica em "Com erro" (Saúde) com o motivo; sombra não manda. Só número sai: nenhuma imagem, rosto ou identificação.

## Meu Gestor: horário da loja (issues#329, 12/2026)

Plugin `Integrations::MeuGestorHoursPlugin` (`meu_gestor_hours`), à parte dos chamados e do movimento (cada um com a sua
chave e o escopo mínimo). Traz o horário de funcionamento e os feriados da loja cadastrados no Meu Gestor (Equipe ›
Pessoas › Lojas) para as automações: "movimento fora do horário dispara o alarme" sem hora fixa, acompanhando feriado e
mudança de horário. O Meu Gestor é o dono do dado; aqui só se lê.

**Como ligar** (técnico ou dono do local): no Meu Gestor, crie a chave em Configurações › Integrações com o acesso
"Ler a escala" (`shifts:read`) ou "Ler a equipe" (`people:read`) (`Api::V1::StoresController::READ_SCOPES`). Aqui, em
Integrações › Meu Gestor · Horário da loja, o endereço já vem preenchido (só `https://`); cole a chave e conecte. As
lojas vêm do `GET /api/v1/stores`; com uma só, ela já vem escolhida, senão escolha em Dados da conta (só vale loja da
lista; trocar de loja apaga o horário da anterior). Recusas: 401 = chave inválida, 403 = "a chave precisa do acesso
Ler a escala ou Ler a equipe", 404 = a loja não existe mais no Gestor (o ponto fica indisponível na hora). A chave fica
cifrada e nunca vai para tela, flash, log, trace nem AuditEvent.

**O que cria:** o aparelho "Horário da loja" (sem cômodo) com dois pontos:
- **Loja aberta** (`onoff`, `writable: false`): ligado com a loja aberta. Não recebe comando de tela, painel,
  assistente nem ponte (`Points::Command` recusa com `not_writable`).
- **Feriados da loja** (`calendar`, gravado por `Calendars.store!`): um evento de dia inteiro, no fuso do local, para
  cada dia fechado por feriado (`closed_days` com `reason: "holiday"`, com o nome do feriado). Dia fechado só pelo dia da
  semana não entra; loja com "abre nos feriados" não tem o feriado (o Gestor já não manda).

**Leitura:** `GET /api/v1/stores/:id/opening?from=<hoje>&to=<hoje+30>` (o Gestor aceita até 31 dias) pelo
`MeuGestorHoursJob`, na fila aos 7 e aos 37 min de cada hora, no Sincronizar e ao salvar a loja. Os intervalos
(`starts_at`/`ends_at` ISO com offset; faixa que passa da meia-noite e feriado já vêm prontos) e o fim da janela lida
(`valid_until`) ficam em `settings["opening"]`. Resposta fora do formato (hora sem offset, por exemplo) conta como erro.

**Virada:** o `tick` de cada minuto (`Integrations.tick`, cada integração no tenant dela) compara `Time.current` com os
intervalos guardados, sem HTTP, e só chama `Point#report!` quando o valor ou a situação mudam.

**Sem dado:** horário não cadastrado no Gestor (`configured: false`) ou janela lida vencida (sem conexão até o fim dela)
deixa o ponto **indisponível com valor nil**, nunca "desligado": o `StateCondition` compara só o valor, e "está
desligado" passaria e dispararia o alarme com a loja aberta. Sem conexão, o ponto segue pelos intervalos guardados até
`valid_until`, com o erro em `last_error` (a tela mostra "seguindo o horário guardado até …"). Ao voltar o dado, volta a
"good" com o valor certo. Só leitura: em sombra também lê, e nada sai da instalação além do pedido.

**Tela** (Integrações › Meu Gestor · Horário da loja, a mesma no app pelo AppScreen): loja, situação agora ("Aberta
agora até 18:00", "Fechada, abre amanhã às 08:00" ou "Indisponível" com o motivo), próximas aberturas, próximos
feriados e a última leitura; estados de lista de lojas vazia, sem loja escolhida, horário não cadastrado, erro de chave
ou de escopo e sem conexão. Exemplo de automação em `docs/automacoes.md` ("Movimento fora do horário").
