# Integração com os outros sistemas da suíte (F9)

minhas-vendas, minhas-compras, meu-gestor ou qualquer outro sistema falam com
a Minha Automação sem código específico de nenhum deles: **entrada** pela API
com uma chave de integração, **saída** pela ação "Chamar HTTP / webhook" e
pelo gatilho webhook. Contrato completo da API em `docs/api/openapi.yaml`.

## Entrada: chave de integração

**Configurações → Chaves** (dono): nome, locais e permissões (`read`,
`command`, `write`). A chave (`svc_...`) aparece uma vez; o outro sistema
manda no cabeçalho `X-Api-Key`. Fora dos locais da chave = 404; ação sem a
permissão = 403; papel x risco continuam valendo (chave do dono).

Base: `https://casa-automacao.minhasuite.com/api/v1` (na rede de casa,
`http://192.168.68.199/api/v1`). Respostas no envelope `{data, meta}`; erro
`{error: {code, message}}`.

### minhas-vendas escreve um valor num helper

Para guardar um valor vindo de fora (preço, meta, recado), crie um helper
**Texto** ou **Número** ("Preço do café", chave `helpers.preco_cafe`). O
sistema escreve:

```bash
curl -X POST "$BASE/points/<id do ponto>/value" \
  -H "X-Api-Key: $CHAVE" -H "Content-Type: application/json" \
  -d '{"value": "12,90"}'
```

Permissão `write`. `POST /points/:id/value` vale **só para ponto de
dispositivo virtual** (helpers); o helper valida (mínimo/máximo/passo, opções
da lista). O id sai de `GET /sites/<local>/devices` → pontos, ou da página do
helper. Mudou o valor = o ponto mudou: automações com gatilho nesse ponto
disparam e o painel atualiza na hora. Para levar o valor a um aparelho (a
etiqueta e-ink, abaixo), comande o ponto do aparelho.

### Preço na etiqueta e-ink de gôndola (OpenEPaperLink)

A integração **Etiquetas e-ink (OpenEPaperLink)** (`docs/integracoes.md`)
transforma cada etiqueta do access point num aparelho com os pontos **Nome**,
**Preço** e **Preço antigo** (texto, comando `set`), **Promoção** (liga/
desliga), **Reenviar** (botão), **Aplicada** (só leitura) e **Bateria** (só
leitura, quando o AP informa). Mudar Nome, Preço, Preço antigo ou Promoção
redesenha a etiqueta: nome no topo, preço em destaque ("R$" menor ao lado do
valor, na cor da etiqueta) e, com Promoção ligada, o selo "Promoção" e o Preço
antigo riscado. A imagem é desenhada no servidor (texto com acento, "R$" e
vírgula). **Aplicada** fica em "Aguardando a etiqueta" até a etiqueta acordar e
receber a imagem (pode levar minutos) e mostra a hora da confirmação.

**Vários comandos seguidos viram um redesenho só.** Cada comando grava o valor
na hora; o envio para a etiqueta espera cerca de 2 s e leva os valores do
momento. Mandar Preço antigo, Preço e Promoção um atrás do outro (como no
exemplo abaixo) gasta uma transferência por Bluetooth, não três, e a etiqueta
não mostra um estado intermediário. Dois jeitos de mudar o preço:

**(a) Automação a partir do helper de preço** (sem código): o sistema escreve
no helper como acima, e uma automação leva o valor para a etiqueta.
Gatilho **Estado** no helper "Preço do café"; ação **Comandar ponto** no
ponto Preço da etiqueta, comando **Ajustar** (`set`) e valor
`{{ trigger.value }}` (Liquid). Em JSON da DSL:

```json
{ "triggers": [ { "type": "state", "point": "<id do helper Preço do café>" } ],
  "actions": [ { "type": "command", "point": "<id do ponto Preço da etiqueta>", "command": "set", "value": "{{ trigger.value }}" } ] }
```

**(b) Direto pela API**, no ponto Preço da etiqueta:

```bash
curl -X POST "$BASE/points/<id do ponto Preço da etiqueta>/commands" \
  -H "X-Api-Key: $CHAVE" -H "Content-Type: application/json" \
  -d '{"command": "set", "value": "12,90"}'
```

Permissão `command`; resposta **202** com o comando, que termina `confirmed`
quando o access point respondeu e o valor foi gravado, ou `failed` (AP fora do
ar ou sem a etiqueta). Promoção com preço antigo, num redesenho só:

```bash
curl -X POST "$BASE/points/<id do Preço antigo>/commands" -H "X-Api-Key: $CHAVE" -H "Content-Type: application/json" -d '{"command": "set", "value": "15,90"}'
curl -X POST "$BASE/points/<id do Preço>/commands"        -H "X-Api-Key: $CHAVE" -H "Content-Type: application/json" -d '{"command": "set", "value": "12,90"}'
curl -X POST "$BASE/points/<id da Promoção>/commands"     -H "X-Api-Key: $CHAVE" -H "Content-Type: application/json" -d '{"command": "on"}'
```

"Confirmado" não é "aplicado": confira o ponto Aplicada (`GET /points/<id>`),
que vira verdadeiro quando a etiqueta recebeu a imagem enviada depois da sua
mudança. Etiqueta que não atualizou: `{"command": "press"}` no ponto Reenviar
pede ao AP para mandar a imagem atual de novo.

**(c) Pela lista de etiquetas** (issues#333), o mesmo que a tela Etiquetas
(`/etiquetas`) faz, sem precisar dos ids dos pontos:

| Método | Caminho | Chave | O que faz |
|---|---|---|---|
| GET | `/e_paper_tags[?site_id=&q=&situacao=&integration_id=&page=]` | `read` | lista paginada (`meta` do Pagy), dos locais da chave/pessoa |
| GET | `/e_paper_tags/:id` | `read` | uma etiqueta |
| PATCH | `/e_paper_tags/:id` `{price, old_price, promo}` | `command` | um comando por campo **alterado**; um redesenho e um envio só |
| POST | `/e_paper_tags/:id/refresh` | `command` | Reenviar (`press` no ponto Reenviar → `/tag_cmd` refresh) |
| GET | `/e_paper_tags/:id/preview.png` | `read` | PNG com o desenho dos valores atuais (feito no servidor; o AP não é consultado) |

Cada etiqueta: `id`, `site_id`, `integration_id` e `access_point` (o AP),
`name` (nulo para quem não vê o MAC quando a etiqueta não tem nome no AP),
`mac` (só técnico/dono), `price`, `old_price`, `promo`, `situation`
(`applied`, `waiting` = aguardando a etiqueta, `offline` = sem sinal),
`battery_v`, `low_battery` (abaixo de `Drivers::OpenEpaperLink::LOW_BATTERY_V`,
2,6 V), `confirmed_at` (quando Aplicada virou verdadeiro), `sent_at` (o último
envio), `last_seen_at`, `redraw_pending` (redesenho agendado), `error` (falha
do último comando), `preview_url`, `width`, `height` e `point_ids` (os pontos
por campo). Preço aceita `12,90`, `12.90`, `R$ 12,90`, `1.234,56` ou vazio e é
gravado como `12,90`; valor inválido = **422** `validation_failed` com
`details.price`/`details.old_price` e nenhum comando. PATCH e refresh respondem
**202** com a etiqueta (já `waiting`) e `commands`. Filtro `q` busca no nome e,
para quem vê o MAC, no MAC. Etiqueta de outro local = **404**; papel abaixo do
risco do ponto = **403**.

```bash
curl -X PATCH "$BASE/e_paper_tags/<id>" -H "X-Api-Key: $CHAVE" -H "Content-Type: application/json" \
  -d '{"price": "12,90", "old_price": "15,90", "promo": true}'
```

### meu-gestor aciona um script

```bash
curl -X POST "$BASE/scripts/<id do script>/run" \
  -H "X-Api-Key: $CHAVE" -H "Content-Type: application/json" \
  -d '{"fields": {"mensagem": "Pedido 123 pronto"}}'
```

Permissão `command`; resposta **202** com a execução. Script que comanda
ponto crítico exige `"confirm_critical": true`. Ver campos e execuções:
`GET /scripts/<id>` e `GET /scripts/<id>/runs` (`read`).

### Comandar um ponto ou ler o estado

```bash
curl -X POST "$BASE/points/<id>/commands" -H "X-Api-Key: $CHAVE" -H "Content-Type: application/json" -d '{"command": "on"}'
curl "$BASE/points/<id>" -H "X-Api-Key: $CHAVE"
curl "$BASE/points/<id>/history?from=2026-10-01T00:00:00-03:00&resolution=1d" -H "X-Api-Key: $CHAVE"
```

### Disparar uma automação (webhook de entrada)

Gatilho **Webhook** na automação → "Gerar token" (mostrado uma vez):

```bash
curl -X POST "$BASE/hooks/automations/<token>" -H "Content-Type: application/json" \
  -d '{"mensagem": "Estoque de leite baixo", "canal": "celular"}'
```

Sem login (o token é o segredo), até 10 KB, 60/min. O corpo chega em
`{{ trigger.data.campo }}` nos textos da automação.

### Minha Eva pergunta o estado da casa ou da loja (`/api/v1/eva`)

A Minha Eva (a assistente da suíte) lê o estado da instalação pelo contrato
dela (`minha-eva/docs/INTEGRACAO.md`, seção 7, "Produto por instalação"). A
ligação é a mesma dos avisos (docs/push.md, "Minha Eva"): **um código só**,
sem copiar endereço nem chave.

1. Na Eva, **Produtos ligados → Ligar Minha Automação** gera um código de 6
   caracteres.
2. No MA, **Integrações → Minha Eva** (dono ou administrador): cole o código.
   Na troca (`POST /api/v1/instalacoes`) o MA manda junto quem é a instalação
   (`instalacao: {id, nome}`: `Tenant#eva_instalacao_id`, `ma-<uuid>`, que vira
   o `conta_id` do vínculo) e, quando há endereço público sob
   `*.minhasuite.com` (acesso remoto ou `APP_HOST`), o `endereco`, uma chave
   **só `read`** nos locais que quem ligou vê (nome "Minha Eva (perguntas)",
   aparece em Configurações → Chaves) e os `locais`. Sem endereço público a
   Eva só recebe avisos.
3. Uma vez por dia (`EvaInboxSyncJob`) o MA reenvia o mesmo por
   `PATCH /api/v1/instalacao` (chave da instalação): endereço novo, locais
   novos e a migração dos vínculos ligados antes (conta aleatória do #322 →
   id da instalação).

Revogar a chave "Minha Eva (perguntas)" no MA corta as perguntas na hora
(401) e ela não volta sozinha (o reenvio vai sem chave; só ligando de novo
com código). Remover a integração Minha Eva revoga a chave. As rotas da Eva
só leem.

| Rota | O que faz |
|---|---|
| `GET /eva/conta` | `{existe, email_verified, vinculo: "confirmado", conta_id, nome, empresas}`: a conta é a instalação (`ma-<uuid>`, com o nome) e as empresas são os locais da chave que o dono dela vê. Ignora `?email` |
| `GET /eva/ferramentas` | `estado_dos_pontos` e `resumo_do_local`, as duas `acesso: "le"`, papel `guest` |
| `POST /eva/ferramentas/<nome>` | `{conta_id, empresa_id (o local), argumentos}` → `{resultado, link}` |

- `estado_dos_pontos` (filtros opcionais `area`, `tipo` = temperatura,
  umidade, porta, luz ou movimento, e `nome`): até 30 pontos com nome, área,
  valor no texto do servidor, unidade, qualidade e há quanto tempo mudou.
- `resumo_do_local`: luzes acesas, portas e janelas abertas, aparelhos sem
  sinal e a temperatura de cada área.
- **Nunca** entram portão, fechadura, sirene, o painel de alarme e ponto de
  risco crítico (regra da ideia: nada disso pela Eva). Nada sensível (IP,
  host, chave técnica, driver, credencial) sai, nem para o dono. Nada é
  gravado nem comandado.
- Erros: sem chave, inválida ou revogada 401; chave sem `read` ou **Bearer do
  app** 403; `conta_id` que não é o desta instalação, local fora da chave ou sem
  papel 403 `forbidden` (sem dado do local); ferramenta que não existe 404;
  argumento fora do schema 422 `validation_failed`.
- `link`: `https://` do acesso remoto, senão o `APP_HOST` (nome, não IP);
  sem nenhum dos dois a resposta vai sem link.
- Código: `Api::V1::Eva::*` e `Eva::Ferramentas`; specs em
  `spec/requests/api/v1/eva/`.

## Saída: ação "Chamar HTTP / webhook"

No editor de automação ou script: **Chamar HTTP / webhook** (`type: "http"`).

| Campo | |
|---|---|
| `method` | GET, POST, PUT, PATCH, DELETE |
| `url` | texto Liquid (`https://vendas.../hook?loja={{ site.name }}`) |
| `headers` | um por linha, `Nome: valor` (Liquid) |
| `secret` | token/senha guardado **cifrado** na definição; entra como `{{ secret }}` em URL, cabeçalhos ou corpo; nunca aparece no trace nem na tela |
| `body` | texto Liquid (JSON montado à mão) |
| `timeout` | 1 a 30 s (padrão 10) |

A resposta vira as variáveis `http_status` e `http_body` (até 1000
caracteres) para os passos seguintes. Status 400+ ou falha de rede = execução
"Falhou". Na simulação nada é enviado.

```json
{ "type": "http", "method": "POST", "url": "https://minhasvendas.minhasuite.com/api/webhooks/casa",
  "headers": "Authorization: Bearer {{ secret }}\nContent-Type: application/json",
  "secret": "tok_...", "body": "{\"evento\": \"porta_aberta\", \"quando\": \"{{ now | date: '%H:%M' }}\"}" }
```

### Proteção contra SSRF

Toda saída para endereço digitado (esta ação e as agendas por link) passa
pelo `SafeHttp`: só `http`/`https`; IP privado, loopback, link-local
(inclusive `169.254.169.254`), CGNAT, multicast e os equivalentes IPv6 são
**bloqueados por padrão**, inclusive depois de redirect (até 3, cada salto
checado) e com a conexão presa ao IP checado (sem DNS rebinding). Para chamar
um sistema da rede de casa, o dono libera em **Configurações → Sistema →
Saída HTTP** (host exato ou faixa CIDR, ex. `192.168.68.0/24`), por
instalação.
