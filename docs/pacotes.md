# Loja de pacotes (Pacote 3)

O HACS do HA, só declarativo: um pacote é um **manifesto versionado** com
itens que entram nos registros que já existem. **Nunca código** (Ruby, JS,
shell): só há os tipos de item de `Packages::ITEMS`, cada item é validado
pelo próprio registro e nada do pacote é executado.

## Onde

Local → **Pacotes** (`/locais/:id/pacotes`): URL → **Ver o que entra**
(pré-visualização com erros e o plano: entra, atualiza, sai) → Instalar.
Na página do pacote: **Procurar versão nova** e **Remover** (tira o que ele
pôs). Ver: qualquer papel; instalar/atualizar/remover: técnico ou dono.
API: `/api/v1/sites/:id/packages` (+ `/preview`) e `/api/v1/packages/:id`.

## Catálogo (aba Explorar)

A lista curada, como a padrão do HACS: `Packages::Catalog` lê o `index.json`
do repositório público
[minhasuite/minha-automacao-marketplace](https://github.com/minhasuite/minha-automacao-marketplace)
(pacotes oficiais em `packages/<key>/`, regras de publicação no
`CONTRIBUTING.md` de lá). **Pacotes › Explorar** (web, e no app pela tela do
servidor) mostra as entradas com busca e etiquetas; "Ver o que entra" leva à
prévia de sempre. O catálogo só aponta: nada instala sem a prévia.

- `PACKAGES_CATALOGS` (URLs https separadas por espaço) troca o catálogo ou
  soma outros no mesmo formato; a chave repetida vale a do primeiro, e só o
  oficial marca "Oficial".
- Entrada com chave inválida ou URL que não é fonte (`SOURCES`) fica de
  fora; catálogo que não responde vira aviso na tela. Cache de 1 h,
  até 256 KB e 300 entradas.

```json
{ "format": 1, "name": "Catálogo oficial do Minha Automação", "packages": [
  { "key": "luz-por-movimento", "name": "Luz por movimento", "description": "…",
    "url": "https://github.com/minhasuite/minha-automacao-marketplace/tree/main/packages/luz-por-movimento",
    "author": "MinhaSuite", "tags": ["luz", "blueprint"], "official": true } ] }
```

## Fontes (`Packages::SOURCES`)

- `https://github.com/dono/repo[/tree/ref[/pasta]]` → `minha-automacao.json|yml|yaml` na raiz ou na pasta (raw).
- `https://gitlab.com/grupo/repo` → idem.
- URL https direta do manifesto (`.json`, `.yml`, `.yaml`).

Tudo pelo `SafeHttp` (IP interno bloqueado), até 512 KB, YAML só com
`safe_load`. Clonar repositório git qualquer ficou de fora de propósito (rodar
`git` com URL de terceiro no servidor não é necessário para ler um manifesto).

## Manifesto

```json
{
  "format": 1,
  "key": "luzes-basicas",
  "name": "Luzes básicas",
  "version": "1.2.0",
  "description": "Blueprints de luz por movimento e um modo da casa",
  "author": "Fulano",
  "items": [
    { "type": "blueprint", "key": "luz-movimento", "name": "Luz por movimento", "domain": "automation", "mode": "restart",
      "inputs": [ { "key": "luz", "label": "Luz", "type": "point" } ],
      "definition": { "triggers": [ { "type": "manual" } ], "actions": [ { "type": "command", "point": { "!input": "luz" }, "command": "on" } ] } },
    { "type": "helper", "key": "modo", "name": "Modo da casa", "helper": "select", "form": { "options_text": "Casa, Fora, Noite" } },
    { "type": "dashboard", "key": "painel", "name": "Painel pronto", "icon": "home", "definition": { "schema_version": 1, "views": [] } },
    { "type": "device_map", "key": "tomada-x", "map": "tuya",
      "data": { "codes": { "add_ele_x": { "name": "Energia", "capability": "measure", "unit": "kWh" } } } }
  ]
}
```

| Tipo | Vira | Validação |
| --- | --- | --- |
| `blueprint` | Blueprint do local (`source: package:<key>`) | o model `Blueprint` |
| `helper` | Helper (`helper` = tipo de `HelperTypes`, `form` = campos do formulário) | o plugin do tipo |
| `dashboard` | Painel do local (formato da F5) | `Dashboards::Schema` |
| `device_map` | Soma ao mapa `tuya` ou `miot` (`DeviceMaps`) | só seções de `DeviceMaps::MERGEABLE` (códigos, categorias, propriedades…), só dados; regex (`patterns`, `skip`) fica no arquivo |
| `automation` | Automação do local, **desligada** (ver "Kits") | `Blueprint#instantiate` + `Automations::Dsl.errors` |
| `script` | Script do local (`kind: "script"`) e o ponto dele, nunca executado (ver "Kits") | `Automation#fields_valid` + `Automations::Dsl.errors(..., fields:)` |
| `scene` | Cena do local, só gravada | o model `Scene` |
| `alert_rule` | Regra de alerta do local, ligada | o model `AlertRule`; canais só os padrão |

`key` do pacote e dos itens: minúsculas, números, `-` e `_` (2 a 60).
Instalar de novo a mesma `key` = atualizar: item com a mesma `type`+`key` é
refeito no mesmo registro, o que saiu do manifesto é removido. Tudo ou nada
(transação). Mapas de dados valem para a instalação (cache de 60 s, limpo ao
instalar/remover).

## Estender

- Fonte nova: classe em `Packages::Sources` com `match?(url)` e `candidates(url)` + nome em `SOURCES`.
- Tipo de item novo: classe em `Packages::Items` (`describe key:, label:`,
  `errors`, `install!` → id, `uninstall!`, `path`) + nome em `ITEMS`.
- Mapa novo: arquivo + linha em `DeviceMaps::FILES` e `MERGEABLE`, e o serviço lendo por `DeviceMaps.apply`.

Provas com `stub_const` e fixtures (WebMock) em `spec/services/pacote3_platform_spec.rb`.

## Card de painel (`card`, ondaA2)

Card de terceiros em JavaScript (como os "custom cards" do HACS):

```json
{ "type": "card", "key": "meu-card", "name": "Meu card", "url": "https://cdn.exemplo.com/meu-card.js",
  "sha256": "sha256-<base64>", "element": "meu-card" }
```

- `sha256`: hash do arquivo (hexa ou o formato do atributo `integrity`). O
  arquivo é baixado uma vez, conferido e guardado pelo hash; se não bater,
  o pacote não instala.
- No painel, o widget "Card de terceiros" roda o card num iframe `sandbox`
  (origem opaca: sem cookie, sem acesso à página nem à API) com `integrity`
  no script. O card recebe `setConfig(config)` e `hass.states` só dos
  pontos escolhidos (entity_id = chave do ponto), como no HA; cards que só
  mostram estado funcionam sem mudança. Comandar a partir do card não existe
  (de propósito: o código de terceiros não fala com a casa).

## Modelo de card (`card_template`) e painel pronto (`preset`) (11/2026)

- `card_template`: um modelo de card (`docs/dashboards.md`, "Modelos de card"):
  `key` (a chave do modelo no local), `name`, `description`, `layout`, `params`,
  `slots`. Validado pelo `Dashboards::CardTemplates`; não sobrescreve modelo do
  local com a mesma chave que não veio deste pacote.
- `preset`: painel pronto como dado: `name`, `icon`, `description`, `fields`
  (entradas: `key`, `label`, `kind` point/points/area/number/text, `filter`,
  `required`, `default`) e `definition` com `{{ fields.<campo> }}`. Validado
  pelo `Schema` depois de trocar os marcadores por valores de exemplo. Não cria
  registro: aparece em Painéis prontos, onde a pessoa escolhe os pontos.
- "Exportar como pacote" (painel ou modelo) gera esse manifesto; "Importar"
  instala o arquivo (fonte `arquivo:<nome>`) pelo mesmo `Packages.install!`.

## Kits de instalação (`fields`, issues#129)

Um **kit** é um pacote com papéis: em vez de cada pessoa ligar os aparelhos um
por um, o manifesto declara os papéis (portão, bomba, câmeras…) e os itens
usam `{{ fields.<papel> }}`. Na prévia, a tela de **de-para** pergunta qual
aparelho adotado faz cada papel e o kit instala tudo de uma vez
(`Packages::Kit`). Os kits oficiais (tag `kit` no catálogo, pasta
`packages/<key>` do
[minha-automacao-marketplace](https://github.com/minhasuite/minha-automacao-marketplace)):

| Kit | Papéis (obrigatório em negrito) | O que entra |
|---|---|---|
| `casa-portao-piscina-cameras` (issues#129) | **portão**, **bomba**, câmeras | aviso e alerta de portão aberto, horário do filtro, cena Saindo de casa, painel |
| `loja-pequena` (issues#151) | **porta**, **luzes da vitrine**, movimento, câmeras | vitrine das 18h às 23h, aviso de porta aberta e de movimento das 20h às 7h, alerta de porta aberta há 30 min, painel |
| `apartamento` (issues#151) | **porta de entrada**, luzes (até 6), ar-condicionado | alerta de porta aberta há 10 min, cena Saindo de casa (desliga luzes e ar; só gravada), painel |
| `galpao-oficina` (issues#151) | **porta ou portão**, **motor ou bomba**, temperatura | alerta de motor ligado há mais de 2 h (regra de alerta, não `max_on_s`: pacote não grava no ponto), de porta aberta há 1 h e de temperatura acima de 40 °C, painel |

Cada manifesto oficial tem cópia idêntica em `spec/fixtures/files/kit_<key>.json`
(`spec/services/packages_kit_spec.rb` e `spec/services/packages_kits_oficiais_spec.rb`):
o spec instala cada um num local de exemplo sem criar nenhum `Command` e
confere que papel opcional vazio tira do plano o que depende dele. Mudou o
manifesto no marketplace, copie de novo para o fixture.

### Papéis (`fields`)

O formato do `fields` do painel pronto (`DataPreset`): `key`, `label`, `hint`,
`kind` (`point`, `points` ou `area`), `filter` (`capability` com vírgula,
`device_class`, `unit`, `numeric`), `required`, `default`, e `suggest`, uma
lista de palavras para a sugestão. Manifesto sem `fields` segue como antes.

- Marcador de papel não declarado é erro na prévia (o `preset` tem os próprios
  `fields` e fica de fora dessa conta).
- `{{ fields.cameras.2 }}` = o 2º ponto de um papel `points`, para um widget
  que pede um ponto só (a câmera do painel).
- Painel (`dashboard`) usa as regras de poda do painel pronto: widget com
  papéis vazios sai, seção vazia sai; com papel obrigatório vazio, é validado
  com os valores de exemplo (`DataPreset::SAMPLE`). Automação, cena e alerta
  são validados com os aparelhos escolhidos (precisam de ponto real).

### O de-para

- **Sugestão** (sem IA): entre os pontos que passam no filtro, ganha o que
  tem mais palavras de `suggest`, do `label` e da `key` no nome do ponto, do
  aparelho ou da área. `point`/`area`: o melhor com nota > 0, senão vazio;
  `points`: todos com nota > 0 (até 8).
- Valor de cada papel: o que veio no pedido (chave presente, mesmo vazia =
  deixar em branco) → o guardado no pacote, se ainda serve → a sugestão → o
  `default`.
- Papel **obrigatório** vazio bloqueia a instalação ("Escolha quem faz:
  Portão."). Papel **opcional** vazio tira do plano o item que depende dele
  (ação `skip`, "Fica de fora"); numa cena sai só o passo daquele ponto (e a
  cena some sem passos); num painel valem as regras de poda.
- Trocar um papel e **Refazer o plano** não grava nada. O botão Instalar
  envia o mesmo formulário (`install=1`), então funciona igual no app pela tela
  do servidor.
- Os valores ficam em `packages.field_values` ({papel → id do ponto, lista de
  ids ou id da área}). Procurar versão nova usa os guardados e marca só os
  papéis novos ou os que deixaram de servir (ponto apagado).

### Sugerir com IA (issues#151)

Na prévia de um kit, com **IA de texto** configurada na instalação
(`AiAccount.pick`, Configurações → IA) e para técnico ou dono (a mesma
permissão da prévia), aparece **Sugerir com IA** ao lado de "Refazer o plano"
(que continua sendo o primeiro botão do formulário: o Enter nunca chama a IA).
Sem IA, a tela fica como antes, sem o botão.

- O botão reenvia o formulário da prévia com `ai_suggest=1` e os papéis
  atuais; **não grava nada** (o `Package` não muda) e instalar continua só pelo
  Instalar. Enquanto espera, o botão gira e o formulário trava
  (`Ss::ButtonComponent(busy:)`, componentes-ui v1.28.0, que funciona fora do
  Turbo).
- `Packages::KitSuggest` pede à IA da instalação (origem `kit`, ver
  `docs/ia.md`) uma escolha por papel **entre as opções que o `Kit#candidates`
  já achou** (até `MAX_OPTIONS` por papel). A resposta passa pelo mesmo filtro
  do de-para (`Kit#accept`): referência fora das opções do papel é descartada,
  `points` corta em 8, e `null` mantém o valor que o papel já tinha. A escolha
  válida passa por cima do que estava no formulário (é um pedido explícito).
- Os papéis escolhidos pela IA ganham o selo **Sugerido pela IA**; o selo
  segue enquanto a pessoa não troca o aparelho (`ai_marks` no formulário). Sem
  IA, limite do mês, falha do provedor, resposta fora do formato ou local na
  sombra: os papéis ficam como estavam e um aviso curto aparece embaixo do
  botão (nunca erro 500).
- A IA só sugere: não instala nem liga nada.

API: `POST /api/v1/sites/:id/packages/preview`, `POST .../packages` e
`PATCH /api/v1/packages/:id` aceitam `fields`; a prévia devolve também
`fields` [{key, label, hint, kind, required, suggestion, value, attention,
origin, options: [{id, name}]}], `ai_notice` e o plano com `skip`. `origin`
diz de onde veio o `value`: `"ia"` (Sugerir com IA), `"palavras"` (a
sugestão pelo nome) ou `null` (a pessoa, o guardado ou o `default`). Com
`ai_suggest: true` a prévia pede a escolha à IA; sem conta de IA responde 200
com a sugestão por palavras e `ai_notice` dizendo que não há IA (também no
limite e na falha). Sem `ai_suggest`, `ai_notice` é `null`. O app recebe o
botão pela tela do servidor (AppScreen), sem versão nova. Quem não manda `fields` vê o
comportamento de antes (guardado + sugestão). Papel obrigatório faltando = 422
`invalid_package` com o papel na mensagem.

### Itens do kit

```json
{ "type": "automation", "key": "portao-aberto", "name": "Portão aberto por muito tempo",
  "blueprint": "aviso-aberto", "inputs": { "sensor": "{{ fields.portao }}", "tempo": "10m" } }
{ "type": "automation", "key": "filtro", "name": "Horário do filtro", "mode": "single",
  "definition": { "triggers": [ { "type": "time", "at": "08:00" } ],
                  "actions": [ { "type": "command", "point": "{{ fields.bomba }}", "command": "on" } ] } }
{ "type": "scene", "key": "saindo", "name": "Saindo de casa", "items": [ { "point": "{{ fields.bomba }}", "value": false } ] }
{ "type": "alert_rule", "key": "portao", "name": "Portão aberto há 30 minutos", "point": "{{ fields.portao }}",
  "operator": "eq", "value": "open", "for_s": 1800, "severity": "warning", "auto_resolve": true }
{ "type": "script", "key": "boa-noite", "name": "Boa noite", "icon": "moon", "mode": "single",
  "fields": [ { "name": "aviso", "label": "Aviso", "type": "text", "default": "Boa noite" } ],
  "definition": { "actions": [ { "type": "script", "script": "{{ items.script.apagar }}", "wait": true },
                               { "type": "notify", "title": "Casa", "message": "{{ aviso }}" } ] } }
```

- `automation`: `blueprint` = `key` de um item `blueprint` do mesmo manifesto
  ou `builtin:<chave>` de config/blueprints (criada pelo
  `Blueprint#create_automation!`), com `inputs`; **ou** `definition` na DSL
  (validada por `errors_in` antes de publicar). Só automação (blueprint de
  script é recusado).
- `scene`: `items` [{`point`, `value`}] (true/false viram ligar/desligar;
  outro valor, `set`; ou `command` explícito).
- `alert_rule`: `point`, `operator`, `value` (texto vira o tipo do ponto:
  `"open"` serve a contato e portão), `for_s`, `severity`, `message`,
  `auto_resolve`, `repeat_s` e `channels` entre `Notifier.default_channels`
  e, desde a exportação (issues#162), `alexa:`/`player:` + um ponto do local
  (`"alexa:{{ fields.echo }}"`); `messenger:<integração>` é recusado (depende
  de integração do local, a pessoa acrescenta depois).
- `script` (issues#150): `name`, `description`, `mode`, `icon`, `fields` (os
  campos tipados do script: `name`, `label`, `type` text/number/boolean/point/
  select, `default`, `required`, `options`) e **um dos dois**: `definition`
  (só `actions`; ponto de campo como `"$nome"`) ou `blueprint` de domínio
  script (`key` de item `blueprint` do manifesto ou `builtin:<chave>`, com
  `inputs`). Blueprint de automação aqui é recusado. Cria o script e, pelo
  `after_save`, o ponto de capacidade `script` dele (`Scripts.sync!`); o ref
  guarda `id`, `point_id` e `digest`.

### Ligar um item a outro (`{{ items.<tipo>.<key> }}`, issues#150)

Automação que aciona cena ou script, ou que usa um helper, guarda o id do
registro. No kit, o item aponta para outro do mesmo manifesto pelo marcador
`items`, trocado na instalação pelo id que aquele item gravou
(`Packages::Refs`). Vale em qualquer texto de `automation`, `script`,
`scene`, `alert_rule` e `dashboard`, e convive com o `{{ fields.<papel> }}`
no mesmo item.

| Marcador | Vira | Onde se usa |
| --- | --- | --- |
| `{{ items.scene.<key> }}` | id da cena | campo `scene` da ação "Acionar cena" |
| `{{ items.script.<key> }}` | id do script | campo `script` da ação "Executar script" |
| `{{ items.script.<key>.point }}` | id do ponto do script | widget do painel (botão "Executar"), comando por ponto |
| `{{ items.helper.<key> }}` | id do ponto do helper | gatilho, condição, comando, passo de cena, `point` do alerta, widget |

Desde a exportação (issues#162) também valem `{{ items.automation.<key>.point }}`
(o ponto liga/desliga da automação, `AutomationPoints`), `{{ items.automation.<key> }}`
e `{{ items.alert_rule.<key> }}` (campo `alert_rule` das ações), e o `helper`
também aponta (helper calculado cuja origem é outro helper do kit). Blueprint
já é ligado por `key`; painel não é apontado por id. Outro tipo, `key` fora do manifesto, sufixo
desconhecido ou marcador em item de outro tipo é erro de validação com o
item e a key.

- **Ordem**: quem é apontado instala antes de quem aponta (ordem
  topológica); entre os livres, vale a de antes (`position` do tipo e a ordem
  no manifesto), então kit sem `items` instala igual. Script que chama script
  instala na ordem das chamadas. **Ciclo** (A → B → A, ou um item apontando
  para si) é erro que cita as keys, e nada é gravado.
- **Validação na instalação**: o validador da DSL e o do alerta procuram o
  ponto, a cena e o script no local, que ainda não existem antes de instalar.
  Por isso, antes de gravar, só a estrutura do marcador é conferida (tipo,
  key, sufixo, ciclo); o item com `items` é validado pelo tipo dentro da
  transação, logo depois de trocar os marcadores pelos ids reais. Erro sobe
  como "item N (key): mensagem" e desfaz tudo. Na prévia (sem instalação), o
  marcador vira um id de exemplo e não dá erro de ponto inexistente.
- **Poda em cascata**: se o item apontado ficou de fora (papel opcional
  vazio, ou ele mesmo podado em cascata), quem aponta também sai, na
  instalação e no plano, com o motivo no campo `reason` ("depende de script
  Boa noite, que ficou de fora"). Exceções, com a mesma poda do papel vazio:
  passo de cena e widget de painel que apontam para item podado saem
  sozinhos (a cena sem passos sai; a seção do painel sem widget sai).

### Instalar não aciona nada

- Automação com ponto **crítico** (`Automations::Dsl.max_risk`) fica só no
  rascunho, como no "Usar" do blueprint; as outras são publicadas, mas
  nascem **desligadas**. Ligar é com a pessoa.
- Script nunca é executado ao instalar (nenhum `run_script!`, nenhum
  `Command`); com ponto crítico fica só no rascunho, como a automação.
- Cena só é gravada (nunca `activate!`). Regra de alerta entra ligada: avisar
  que o portão já está aberto é o comportamento certo, e aviso não comanda
  aparelho.
- Em local na sombra, tudo herda a sombra (`Shadow`). Tudo ou nada, na
  transação da instalação. O spec confere que instalar o kit oficial não cria
  nenhum `Command` (spec/services/packages_kit_spec.rb).

### Atualizar e remover

- Reinstalar refaz cada item no mesmo registro (`type` + `key`), então os
  ids não mudam e os marcadores `items` resolvem para os mesmos registros. O
  ref da automação e do script em `installed` guarda o `digest` do que o kit
  gravou: se a pessoa mudou a publicada ou o rascunho, a atualização **não
  sobrescreve**: a versão nova vai para o rascunho, com aviso no plano e
  depois de instalar. Item que saiu do manifesto, ou que saiu em cascata, é
  desinstalado.
- **Remover** apaga as automações, scripts (e o ponto deles, pelo
  `after_destroy`), cenas, alertas, painéis e helpers que o kit pôs, e nada
  além; a confirmação lista as automações e os scripts editados que vão sair
  junto.

### Exemplo de kit

```json
{ "format": 1, "key": "garagem", "name": "Garagem", "version": "1.0.0",
  "fields": [ { "key": "portao", "label": "Portão", "kind": "point", "required": true,
                "filter": { "capability": "contact,gate" }, "suggest": ["portão", "portao", "gate"] } ],
  "items": [
    { "type": "automation", "key": "aberto", "name": "Portão aberto", "blueprint": "builtin:aviso_aberto",
      "inputs": { "sensor": "{{ fields.portao }}", "tempo": "15m" } },
    { "type": "alert_rule", "key": "alerta", "name": "Portão aberto há 1 hora", "point": "{{ fields.portao }}",
      "operator": "eq", "value": "open", "for_s": 3600 } ] }
```

(O `builtin:aviso_aberto` aceita só contato; para portão também, traga o
blueprint no manifesto, como o kit oficial.)

Kit com as peças ligadas (`items`): o helper "Modo da casa" dispara a
automação, que aciona a cena e o script; o script chama outro script, o
alerta olha o helper e o painel tem o botão do script (cópia completa em
`spec/fixtures/files/kit_modo_noite.json`).

```json
{ "format": 1, "key": "modo-noite", "name": "Modo noite", "version": "1.0.0",
  "fields": [ { "key": "luz", "label": "Luz da sala", "kind": "point", "filter": { "capability": "onoff" } } ],
  "items": [
    { "type": "helper", "key": "modo", "name": "Modo da casa", "helper": "select", "form": { "options_text": "Casa, Fora, Noite" } },
    { "type": "script", "key": "apagar", "name": "Apagar a sala",
      "definition": { "actions": [ { "type": "command", "point": "{{ fields.luz }}", "command": "off" } ] } },
    { "type": "script", "key": "boa-noite", "name": "Boa noite",
      "definition": { "actions": [ { "type": "script", "script": "{{ items.script.apagar }}", "wait": true } ] } },
    { "type": "scene", "key": "noite", "name": "Noite",
      "items": [ { "point": "{{ fields.luz }}", "value": false }, { "point": "{{ items.helper.modo }}", "command": "select", "value": "Noite" } ] },
    { "type": "automation", "key": "virou-noite", "name": "Virou noite",
      "definition": { "triggers": [ { "type": "state", "point": "{{ items.helper.modo }}", "to": "Noite" } ],
                      "actions": [ { "type": "scene", "scene": "{{ items.scene.noite }}" },
                                   { "type": "script", "script": "{{ items.script.boa-noite }}" } ] } },
    { "type": "alert_rule", "key": "fora", "name": "Casa em modo Fora", "point": "{{ items.helper.modo }}", "operator": "eq", "value": "Fora" },
    { "type": "dashboard", "key": "painel", "name": "Noite", "definition": { "schema_version": 1, "views": [ { "id": "casa", "title": "Casa",
      "sections": [ { "id": "noite", "title": "Noite", "widgets": [ { "id": "boa", "type": "tile", "bind": "{{ items.script.boa-noite.point }}" } ] } ] } ] } } ] }
```

Sem a luz (papel opcional vazio), o script `apagar` fica de fora; com ele
saem, em cascata, o `boa-noite` e a automação (o plano diz por quê), o passo
da luz na cena e o botão do painel. Instala na ordem helper → apagar →
boa-noite → painel → cena → automação → alerta.

## Exportar como kit (issues#162)

O caminho de ida: a casa configurada vira um kit que outra instalação (ou o
integrador, no próximo cliente) importa pelo mesmo `Packages.install!`, com o
de-para de sempre. Serviço `Packages::KitExport` (ao lado do
`Dashboards::Export`, reaproveitando o `manifest`, o `slug` e o `Refs` dele).

- **Web:** Local → **Pacotes** → **Exportar como kit**
  (`/locais/:id/pacotes/exportar`), ao lado do "Ver o que entra". Marca os
  tipos e os registros (padrão: tudo do local); o resumo ao lado mostra o que
  vai no kit, o que **vai junto** (citado por outro item), os papéis, os campos
  para preencher depois e os avisos. **Baixar kit** entrega `<slug do local>.json`.
  Só técnico ou dono (o papel de instalar pacote); morador não vê o botão.
- **API:** `GET /api/v1/sites/:site_id/kit/export` com `types[]` e
  `ids[<tipo>][]` opcionais (sem eles, tudo) → `{ data: { kit, added: [{type,
  key, name}], warnings, fill, fields } }`; o `kit` é o mesmo arquivo da web.
  Chave de integração com `read` e o local na chave (fora = 404). Kit acima dos
  limites = 422 `invalid_kit` com a mesma mensagem da web.
- **App:** sem tela própria (gerar arquivo é tarefa de tela grande); usa a API
  ou a tela do servidor.

### O que entra e como

| Tipo | Sai como | De onde |
| --- | --- | --- |
| `automation` | `definition` (DSL), `mode`, `description` | a versão publicada; nunca publicada = fica fora, com aviso |
| `script` | `definition`, `fields`, `icon`, `mode` | idem |
| `scene` | `items` [{`point`, `command`, `value`}] | a cena |
| `helper` | `helper` + `form` (o formulário refeito do ponto) | o ponto; se o formulário não passa no próprio importador, o helper não vai e quem o cita recebe um papel |
| `alert_rule` | `point`, `operator`, `value`, `for_s`, `severity`, `message`, `auto_resolve`, `repeat_s`, `channels` | só o 1º passo do aviso (com mais de um, aviso) |
| `dashboard` | `definition` | a publicada (`published`); automático ou nunca publicado fica fora |

- **Papéis:** cada id de ponto ou área fixo vira um papel (`fields`, `kind`
  point/area, `filter.capability` do ponto, `required: false`: papel vazio
  tira o item, como em todo kit). Um papel por ponto no kit inteiro. Vale para
  id em texto, em número e dentro de texto (`alexa:<ponto>`, `player:<ponto>`).
  Ponto citado pela **chave** em texto Liquid (`points["sala.luz"]`) fica como
  texto.
- **Marcador `items`:** o id de um registro que vai no kit vira o marcador,
  nunca papel: cena → `items.scene.<key>`, script → `items.script.<key>` (o
  ponto dele: `.point`), helper (o ponto) → `items.helper.<key>`, automação (o
  ponto) → `items.automation.<key>.point`, regra de alerta → `items.alert_rule.<key>`.
- **Vai junto:** registro citado e fora da escolha entra sozinho (fechamento
  transitivo, com visitados: script que chama script, ciclos) e aparece em
  `added`. Item que ainda cita algo que não vai no kit (conjunto de dados,
  integração, etiqueta, script nunca publicado) fica fora, com aviso, e quem
  depende dele sai em cascata.
- **Ordem:** estável (tipo e nome) com a dependência antes de quem a usa
  (`Refs.order`). Ciclo vira aviso (o importador recusa kit com ciclo).
- **Limites:** mais de `Packages::MAX_ITEMS` (100) itens, mais de 30 papéis
  (`DataPreset::MAX_FIELDS`) ou mais de 512 KB = erro antes de baixar ("Escolha menos").

### O que nunca sai

- **Segredo** da ação "Chamar HTTP" (`{"enc" => …}`), **cabeçalhos**, e todo
  valor de chave de credencial/rede de `Sensitive::KEYS` (token, senha, host,
  ip, mac…): saem vazios e anotados em `fill`.
- **URL** com usuário/senha, com IP, com host da rede local (`.local`,
  `.lan`, nome sem ponto) ou com parâmetro de consulta de `Sensitive::KEYS`
  (`?token=`): sai vazia, em `fill`. URL pública sem nada disso fica (não é o
  `Sensitive.mask` cego, que apagaria toda `url`). URL com id de registro que
  não vai no kit ("/paineis/<id>" no toque do aviso) também sai vazia.
- **Texto livre** com IP, MAC ou URL privada: o trecho vira `[preencher]`, em `fill`.
- **Canal de mensageiro** (`messenger:<integração>`) e aviso para **uma pessoa**
  (`user:<id>`) saem, com aviso; lista de canais que esvazia vira os padrão.
- Nunca entram: aparelhos, integrações, credenciais, leituras, histórico,
  pessoas, conjuntos de dados nem nada de outro local. O spec varre o JSON
  atrás de cada id do local (`spec/services/packages_kit_export_spec.rb`).

`fill` (no item) = caminhos que quem importa preenche. Na importação, a
automação ou o script com `fill` é validado com um texto de exemplo nesses
campos e entra **só no rascunho**, com eles vazios (`AutomationItem.with_fill`).

### Exemplo de kit exportado

```json
{ "format": 1, "key": "casa-da-praia", "name": "Casa da Praia", "version": "1.0.0",
  "description": "Kit exportado de Casa da Praia",
  "items": [
    { "type": "helper", "key": "modo-da-casa", "name": "Modo da casa", "helper": "select",
      "form": { "options_text": "Casa, Fora, Noite", "restore": true } },
    { "type": "scene", "key": "noite", "name": "Noite",
      "items": [ { "point": "{{ fields.sala_luz }}", "command": "off" },
                 { "point": "{{ items.helper.modo-da-casa }}", "command": "select", "value": "Noite" } ] },
    { "type": "automation", "key": "virou-noite", "name": "Virou noite", "mode": "single",
      "definition": { "triggers": [ { "type": "time", "at": "22:00" } ],
                      "conditions": [ { "type": "state", "point": "{{ items.helper.modo-da-casa }}", "is": "Noite" } ],
                      "actions": [ { "type": "scene", "scene": "{{ items.scene.noite }}" },
                                   { "type": "http", "method": "POST", "url": "", "headers": "", "secret": "" } ] },
      "fill": [ "definition.actions.1.url", "definition.actions.1.headers", "definition.actions.1.secret" ] } ],
  "fields": [ { "key": "sala_luz", "label": "Luz da sala", "kind": "point", "filter": { "capability": "onoff" }, "required": false } ] }
```
