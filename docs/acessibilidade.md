# Acessibilidade das telas do cliente (leitor de tela)

O que o cliente final usa no dia a dia (entrar, Início/painel, aparelho e ponto, Avisos) precisa funcionar com
**TalkBack** no app e com **NVDA** (Windows) ou **Orca** (Linux) na web. Este documento traz o roteiro da
conferência manual, o que já foi achado e corrigido (issues#127, 06/12/2026), o que ficou pendente e como
rodar as auditorias automáticas.

Fora deste roteiro (fica para outro card): Configurações, editor do painel, automações, planta baixa e mapa;
widget da tela inicial, relógio, carro e atalhos do ícone.

## Auditorias automáticas

| Onde | Arquivo | O que confere |
|---|---|---|
| Web | `spec/requests/acessibilidade_spec.rb` | Nokogiri sobre o HTML de `/entrar`, `/` (Início), `/dispositivos/:id`, `/pontos/:id` e `/notificacoes`: todo `button`, `a[href]`, `input`, `select` e `textarea` com nome acessível (texto, `aria-label`, `aria-labelledby` ou `label[for]`); `img` com `alt`; `svg` decorativo com `aria-hidden`; um `h1` por página e sem pular nível; nenhum `tabindex` positivo; nenhum clicável não nativo sem `role` e `tabindex`; ids únicos; `outline-none` só no `<main>`; chave com estado (`aria-pressed`/`aria-checked`) com o **nome** no rótulo, não a ação; campo nunca nomeado pelo `name` técnico; as regiões vivas e o `<dialog>` da confirmação na página. |
| App | `../minha-automacao-app/test/acessibilidade_test.dart` | `ssA11yAudit` completo (alvo de 48 × 48, rótulo em todo tocável e texto em 1,6×) em entrar, Início (todos os widgets de `test/fixtures/api.json`), folha do ponto, aparelho e Avisos, no claro e no escuro; o que o tile diz (ligado, desligado, sem sinal); os anúncios do comando (enviando, feito), do erro (no aviso, que é região viva), do erro de entrar e do aviso novo. |

Rodar:

```bash
# web (devcontainer)
docker compose -f .devcontainer/docker-compose.yml exec -T app bash -c 'cd /app && bundle exec rspec spec/requests/acessibilidade_spec.rb'
# com A11Y_DUMP=1 o spec grava o HTML de cada tela em tmp/a11y-*.html (para ler o que o leitor recebe)

# app (container Flutter, ver o CLAUDE.md do app)
flutter test test/acessibilidade_test.dart
```

## Como a tela fala (o que foi decidido)

- **Tile de aparelho.** Dois alvos: o cartão (“Luz da sala: Ligado, botão, toque duas vezes para abrir
  detalhes”) e a chave do ícone (“Luz da sala, chave, ligada, toque duas vezes para desligar”). Na web, a chave
  é `button role="switch" aria-checked` com o nome no `aria-label` e a ação no `title`; o link dos detalhes lê
  nome e estado (“Luz da sala Ligado”). Sem sinal: “Luz da sala: Sem sinal” e a chave desativada.
- **Chave de linha** (“Ligados agora”, linhas, dial, recursos do tile, página do ponto): `aria-pressed` com o
  **nome** no rótulo (“Luz da sala, botão alternar, pressionado”); a ação (“Desligar”) fica no `title`. Antes o
  rótulo dizia a ação e o leitor falava “Desligar Luz da sala, pressionado”.
- **Campo de valor** (passo −/+): rótulo “Novo valor de Brilho (%)”; o −/+ dizem “Diminuir” e “Aumentar”.
  Slider do painel: `aria-valuetext` com a unidade (o `ss-range` da gem).
- **Anúncios sem tirar o foco.** Web: `web/shared/_live` (duas regiões vivas, polida e assertiva, já na página
  ao carregar) e o `a11y_live_controller`: form que posta em `/comando` diz “Enviando: Desligar Luz da sala”,
  depois “Feito: …” (polido) ou “Não deu certo: …” (assertivo); o sino com mais não lidos diz “Avisos: 3 não
  lidos”. O erro de entrar já vem no aviso de erro da gem (`role="alert"`). App: `announcer(context)`
  (`core/ui/feedback.dart`, `SemanticsService.sendAnnouncement`) para enviando/feito e aviso novo (o
  `NoticesBell` ouve a contagem); o erro do comando vai no aviso (`SsToast`, região viva) já com a ação e o
  aparelho (“Não deu certo: Ligar Luz da sala. Não respondeu”), para não ser lido duas vezes; o erro de entrar
  é o `SsAuthError`, região viva desde o componentes_ui v1.26.1.
- **Chave do ponto no app** (aparelho, folha do ponto): `SsSwitch(semanticLabel: nome)` — “Luz da sala, chave,
  ligada”.
- **Confirmação de comando crítico**: web, `<dialog>` nativo da gem (foco no diálogo, Esc fecha e o foco volta
  ao botão que abriu); app, `showSsConfirm` (rota de diálogo: o foco vai para ela e volta ao fechar).
- **Fundo fora da leitura**: papel de parede do painel no app com `excludeFromSemantics`; arte de vazio da
  gem já é decorativa (`aria-hidden`).

## Achados e correções (issues#127)

| # | Onde | Achado | Correção |
|---|---|---|---|
| 1 | Web, Avisos | Título pulava de `h1` para os dias (`h3`) da central | `h2` “Lista de avisos” (só para o leitor) antes da central |
| 2 | Web, ponto e painel | Campo do valor nomeado “value” (o `name`): o rótulo escondido ficava de fora porque o componente punha `aria-label` | Rótulo pelo próprio `Ss::StepperInputComponent` (`label:` + `hide_label:`), com a unidade |
| 3 | Web, painel e ponto | Chave `aria-pressed` com a ação no rótulo (“Desligar Luz da sala, pressionado”) | Rótulo = nome; ação no `title` (como a gem documenta) |
| 4 | Web, todas | Resultado do comando e aviso novo não eram anunciados (o tile é trocado inteiro pelo Turbo e região viva recém-inserida não fala) | Regiões vivas fixas + `a11y_live_controller` |
| 5 | App, entrar | Erro de entrar (`SsAuthError`) não era região viva | componentes_ui v1.26.1 (`Semantics(liveRegion: true)`) |
| 6 | App, comando | Enviando/feito não eram anunciados; o erro não dizia de qual aparelho | `announcer` + mensagem do aviso com ação e aparelho |
| 7 | App, Avisos | Aviso novo não era anunciado | `NoticesBell` anuncia quando a contagem sobe |
| 8 | App, Início | Papel de parede entrava na leitura como imagem sem nome | `excludeFromSemantics: true` |
| 9 | App, aparelho e folha do ponto | Chave do ponto (`SsSwitch`) era “tocável sem rótulo”: o `Semantics(label:)` de fora não chegava no nó do toque e o TalkBack falava só “chave” | componentes_ui v1.26.1 (`SsSwitch(semanticLabel:)`), usado no `PointControl` |

## Pendente

- **A rodada manual** com TalkBack e NVDA/Orca, seguindo o roteiro abaixo (a esteira não opera celular nem
  leitor de tela). Anote aqui o que o leitor disser diferente do esperado.
- Unidade do campo −/+ ao lado do número continua `aria-hidden` na gem (o rótulo do MA já diz a unidade); se
  outro produto precisar, a correção é na gem (`aria-describedby`).
- Telas fora do escopo (ver o topo).

## Roteiro manual

Antes: TalkBack ligado (Configurações → Acessibilidade); na web, NVDA (Windows, Firefox ou Chrome) ou Orca
(Linux), navegando com Tab, Shift+Tab, H (títulos) e as setas. Conferir no claro e no escuro: o contorno do
foco precisa aparecer em todo controle.

### Entrar

| Controle | App (TalkBack) | Web (NVDA/Orca) |
|---|---|---|
| Título | “Minha Automação” | “Entrar, título nível 1” |
| Servidor, endereço de casa, e-mail, senha | nome do campo + “caixa de edição” | “E-mail, edição, obrigatório” / “Senha, edição protegida” |
| Mostrar senha | “Mostrar senha, botão” | — |
| Entrar | “Entrar, botão” | “Entrar, botão” |
| Erro (senha errada) | lido sozinho, sem mexer o foco: “E-mail ou senha incorretos” | lido sozinho (alerta) |

### Início (painel)

| Controle | App | Web |
|---|---|---|
| Abas das visões | nome da aba + “aba, n de N” | links “Sala”, o atual com “atual” |
| Tile de luz | cartão: “Luz da sala: Ligado, botão”; chave: “Luz da sala, chave, ligada, toque duas vezes para desligar” | chave: “Luz da sala, alternar, ligado”; link: “Luz da sala Ligado” |
| Tocar na chave | “Enviando: Desligar Luz da sala”, depois “Feito: Desligar Luz da sala”; o foco fica na chave | o mesmo, pela região viva |
| Aparelho sem sinal | “Luz da sala: Sem sinal”, chave “desativada” | “Sem sinal” no tile |
| Falha do comando | “Não deu certo: Desligar Luz da sala. Não respondeu” | “Não deu certo: Desligar Luz da sala” (assertivo) + o erro |
| Brilho (slider) | “Brilho, 40 %, controle deslizante” | “Ajustar Brilho, 40%, controle deslizante” |
| Sino | “Avisos, botão” (com a contagem); aviso novo: “Avisos: 3 não lidos” | “Avisos, 3 não lidos, botão”; aviso novo anunciado |
| Comando crítico | diálogo com o foco nele; Voltar fecha e o foco volta ao tile | `<dialog>`: foco nele, Esc fecha, foco volta ao botão |

### Aparelho e ponto

| Controle | App | Web |
|---|---|---|
| Título | nome do aparelho | “Quadro da sala, título nível 1” |
| Tiles dos pontos | como no Início | como no Início |
| Folha do ponto (app) | título do ponto, controles com nome, gráfico das 24 h; Voltar fecha | — |
| Campo de valor | “Novo valor de Brilho, 40 %” e “Diminuir”/“Aumentar” | “Novo valor de Brilho (%), botão giratório, 40” |
| Favorito | — | “Favorito, alternar, pressionado/não pressionado” |
| Histórico | — | “Histórico, título nível 2”; faixas 24h/7d… como links, a atual com “atual” |

### Avisos

| Controle | App | Web |
|---|---|---|
| Título | “Avisos” | “Avisos, título nível 1”; “Lista de avisos, nível 2”; dias em nível 3 |
| Filtros | chips com “selecionado” | caixas de seleção com rótulo |
| Aviso | título, texto, quando, “não lido” | o mesmo, com os botões de resposta pelo nome |
| Marcar todas como lidas | “Marcar todas como lidas, botão” | idem |
