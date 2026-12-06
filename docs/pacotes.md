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
(`Packages::Kit`). O kit oficial é o
[Casa com portão, piscina e câmeras](https://github.com/minhasuite/minha-automacao-marketplace/tree/main/packages/casa-portao-piscina-cameras).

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

API: `POST /api/v1/sites/:id/packages/preview`, `POST .../packages` e
`PATCH /api/v1/packages/:id` aceitam `fields`; a prévia devolve também
`fields` [{key, label, hint, kind, required, suggestion, value, attention,
options: [{id, name}]}] e o plano com `skip`. Quem não manda `fields` vê o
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
  `auto_resolve`, `repeat_s` e `channels` só entre `Notifier.default_channels`
  (`alexa:<ponto>` e `messenger:<integração>` são recusados: dependem do
  local, a pessoa acrescenta depois).

### Instalar não aciona nada

- Automação com ponto **crítico** (`Automations::Dsl.max_risk`) fica só no
  rascunho, como no "Usar" do blueprint; as outras são publicadas, mas
  nascem **desligadas**. Ligar é com a pessoa.
- Cena só é gravada (nunca `activate!`). Regra de alerta entra ligada: avisar
  que o portão já está aberto é o comportamento certo, e aviso não comanda
  aparelho.
- Em local na sombra, tudo herda a sombra (`Shadow`). Tudo ou nada, na
  transação da instalação. O spec confere que instalar o kit oficial não cria
  nenhum `Command` (spec/services/packages_kit_spec.rb).

### Atualizar e remover

- Reinstalar refaz cada item no mesmo registro (`type` + `key`). O ref da
  automação em `installed` guarda o `digest` do que o kit gravou: se a pessoa
  mudou a publicada ou o rascunho, a atualização **não sobrescreve**: a versão
  nova vai para o rascunho dela, com aviso no plano e depois de instalar.
- **Remover** apaga as automações, cenas, alertas, painéis e helpers que o kit
  pôs, e nada além; a confirmação lista as automações editadas que vão sair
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
