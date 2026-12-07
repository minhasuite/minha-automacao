# IA da instalação (Lote 2)

O equivalente ao `ai_task` e ao `conversation` do Home Assistant. Usa a chave
do próprio usuário, por provedor, guardada cifrada no banco. É a única IA do
MA: não há IA paga da suíte nem plano (produto aberto).

## Provedores como plugins

Cada provedor é uma classe em `app/services/ai/providers/`, subclasse de
`Ai::Providers::Base`, registrada em `Ai::PROVIDERS`
(`app/services/ai.rb`). Nada de `case` por provedor fora dela: a tela, a
ação e o "Perguntar à casa" perguntam ao registro.

```ruby
class Ai::Providers::MeuProvedor < Ai::Providers::Base
  describe key: "meu", label: "Meu provedor", default_model: "m-1", models: %w[m-1 m-2],
           capabilities: %i[text image structured], env: nil, base_url: "https://api.exemplo.com",
           custom_url: false, key_required: true, hint: "Onde pegar a chave."

  def complete(model:, system:, user:, schema:, max_tokens:, timeout:, effort: nil, temperature: nil)
    # user: texto ou blocos [{type: "image", source: {media_type, data}}, {type: "text", text}]
    # schema nil = texto livre. Devolve Result.new(data:, usage: {input:, output:}).
  end
end
```

Mais o nome em `Ai::PROVIDERS` e um spec. `capabilities` (de
`Ai::CAPABILITIES`): `text`, `image`, `structured` (JSON schema), `tools`,
`temperature`. O `Ai::Request` recusa imagem ou saída estruturada em quem não
declara, e só manda a temperatura para quem declara. Erro: `Ai::Client::Error`
ou `TransientError` (429, 5xx, rede), sempre com mensagem genérica; o corpo
cru da resposta vai só para o log, sem o prompt.

| Provedor | Chave | Modelo padrão | Observação |
|---|---|---|---|
| `anthropic` | console.anthropic.com | `claude-sonnet-5-5` (`claude-haiku-5-5` é a opção barata) | gem `anthropic`; saída estruturada por `output_config.format`; sem temperatura (os modelos 5.5 recusam) |
| `openai` | platform.openai.com | `gpt-5-mini` | `/chat/completions` por Net::HTTP; sem temperatura (modelos de raciocínio) |
| `gemini` | aistudio.google.com | `gemini-3.5-flash` | `generateContent` por Net::HTTP |
| `ollama` | opcional | `llama3.2` (`llava`, `qwen2.5vl`, `gemma3` para imagem) | URL configurável, pelo `SafeHttp`: libere o IP em Configurações → Sistema → Saída HTTP |
| `local_audio` | opcional | `whisper-1` (transcrição), `tts-1` (fala) | Só voz (Lote 5): servidor da casa compatível com `/v1/audio` (faster-whisper-server/speaches, openedai-speech com Piper), pelo `SafeHttp` |

### Voz (Lote 5, G14)

`stt` (voz para texto) e `tts` (texto para fala) são capacidades como as
outras. O provedor que as declara implementa `transcribe(audio:, media_type:,
model:, language:, timeout:)` e `speak(text:, model:, voice:, timeout:)` e
diz `stt_model`, `tts_model` e `tts_voice`. OpenAI (`gpt-4o-mini-transcribe`,
`gpt-4o-mini-tts`) e "Voz local" usam o mesmo formato
(`Ai::Providers::OpenaiAudio`); Gemini transcreve pelo `generateContent` e
fala em PCM, que vira WAV. `Ai::Audio` escolhe a conta com a capacidade
(`AiAccount.pick(capability:)`: provedor só de voz não entra na escolha de
texto), confere o limite do mês e registra o `AiCall` sem o áudio nem o
texto. O "Testar conexão" de provedor só de voz gera uma fala curta.

### Voz local Wyoming (apps, 11/2026)

`Ai::Providers::Wyoming` (`wyoming`, capacidades `stt`/`tts`, sem chave):
fala o protocolo Wyoming (cliente `::Wyoming`, TCP curto com timeout) com os
apps Whisper (10300) e Piper (10200) do catálogo. Endereço `tcp://IP`
(portas padrão) ou `tcp://IP:porta-stt?tts=porta-tts`; o `AiAccount` aceita
`tcp://` além de http(s). Transcrever exige WAV PCM (o botão Falar já grava
assim); a fala volta em WAV. Voz pt-BR offline (`pt_BR-faber-medium`).
O "Conectar" da página do app cria a conta.

Provedor que roda na rede da casa declara `local: true` no `describe`
(Ollama, Voz local, Wyoming): o Assistente de voz o prefere e o usa sem
internet (`docs/assistente.md`, "Voz offline").

O **Ollama** já era provedor; o app `ollama` do catálogo liga sozinho:
Conectar cria a conta com `http://IP:11434` e o modelo pequeno do
manifesto, libera o IP na Saída HTTP e baixa o modelo pela fila
(`AiPrepareJob` → `prepare(account)` do provedor, `/api/pull`). Provedor que
precisa preparar algo implementa `self.prepare(account)`.

## Falhas passageiras e motivo técnico (paineis-ia, 14/11/2026)

O "IA fora do ar" da casa (aviso do script da automação quando `analise.data` não vem) disparava
todo dia às 09:00 com a conta Anthropic ok. Causa: o **Vigia** pedia saída estruturada com o
`max_tokens` padrão de 1000, e os modelos atuais (Haiku/Sonnet 5.5) **pensam por padrão**: o
raciocínio conta no `max_tokens`, a resposta parava em `stop_reason: max_tokens` com o JSON pela
metade (~7 s, sempre) e virava "formato inesperado". As falhas de ~0,5 s ("não conseguiu responder")
e de 60 s (tempo esgotado) eram passageiras (429/5xx/529 ou conexão presa) sem nova tentativa.

- `Ai::Request::MAX_TOKENS` = 16000 (só se paga o que o modelo usa); cortou mesmo assim
  (`Ai::Client::TruncatedError`, também no OpenAI `finish_reason: length` e no Gemini
  `MAX_TOKENS`), tenta **uma vez** com o dobro (teto `MAX_TOKENS_CAP` = 32000).
- `Ai::Client::TransientError` (429, 5xx, 529 `overloaded_error`, tempo esgotado, rede) ganha nova
  tentativa com espera crescente (`BACKOFF`: em segundo plano — automação, montar painel — 2 s e 8 s,
  com alguém olhando 1 s) ou o `retry-after` do provedor (até 30 s). Tempo por tentativa: 90 s em
  segundo plano, 60 s com alguém olhando (quem chama pode passar `timeout:`).
- Um `AiCall` por pedido: `attempts` e `detail` (motivo técnico curto: `HTTP 529 overloaded_error`,
  `tempo esgotado (90s)`, `stop_reason max_tokens (limite 1000, saída 1000)`, `JSON inválido (…)`),
  nunca prompt nem resposta; os tokens das tentativas cortadas somam no custo. Aparecem no título do
  resultado em Configurações → IA e na "Linha do tempo da IA".
- Falha passageira que a nova tentativa resolve não chega à automação (o `analise.data` vem), então o
  aviso "IA fora do ar" só sai quando a IA está mesmo fora. Spec: `spec/services/ai_retentativa_spec.rb`.

## Configurações → IA

`/configuracoes/ia` (administradores veem, o Dono muda):
- Um cartão por provedor: chave (`AiAccount.api_key`, `encrypts`; vazio
  mantém a guardada; nunca volta para a tela), endereço (só Ollama), modelo,
  ligado e "Testar conexão" (pergunta curta, conta como chamada `teste`).
- Provedor padrão e limite do mês em US$ e/ou em chamadas
  (`tenants.settings["ai"]`: `default_provider`, `limit_usd`, `limit_calls`).
- Diagnóstico no resumo diário (issues#137): caixa "Incluir o diagnóstico com IA no resumo diário"
  (`diagnosis_enabled`, desligado por padrão), com o aviso do que vai ao provedor. Ver "Diagnóstico do
  resumo diário" abaixo.
- Uso: cada chamada (`AiCall`): origem (automação, pergunta, teste, voz, painel, resumo, kit), local,
  provedor, modelo, tokens, custo estimado (`ModelPrice`) e resultado. Nunca o
  prompt nem a resposta.

**Limite (`Ai::Budget`)**: passou do limite, a próxima chamada é bloqueada
(`AiCall` com `status: "blocked"`, não conta no gasto; a pulada por quadro igual, `skipped`, também não) e os administradores
recebem um aviso, uma vez por mês (`dedup_key`). Com `continue_on_error`, a
automação segue.

## Ações da DSL

- **`ai_task` "Pedir à IA"**: pedido em Liquid (pontos, variáveis,
  `trigger`), instruções de sistema, imagens (quadro das câmeras agora pelo
  go2rtc, URL https pelo `SafeHttp` ou anexo `/rails/active_storage/...`, até
  4), saída livre ou estruturada (um campo por linha, `nome: texto|número|
  inteiro|sim/não|lista descrição`, ou um JSON schema de objeto),
  temperatura, limite de tokens, provedor e modelo opcionais. Resposta pelo
  contrato `response_variable`: `{data, provider, model, tokens, cost}`
  (`{{ ia.data }}`, `ia.data.anomalia` na expressão). O trace mostra só
  provedor, modelo, tokens e quantas imagens.

  **Pular quadro igual** (issues#134, desligado por padrão): com câmera na ação, "Pular se o quadro for quase
  igual ao último enviado" (`skip_same`) compara o quadro que a ação já buscou com o último que foi de fato para a
  IA **nesta automação** (`Ai::FrameDiff`): miniatura 64×36 em cinza, conta a fração de pixels cuja diferença passa
  de 25/255 (não a média do quadro: uma pessoa pequena sumiria na média). Abaixo do limiar em **todas** as câmeras
  = pula. O limiar é `skip_threshold` (% de pixels mudados, padrão 1, de 0,1 a 50); alto demais pula a pessoa
  parada na calçada. Câmera sem quadro, primeira vez (sem referência) ou imagem por URL/anexo = não entra na
  conta e a IA é chamada. A referência fica no `Rails.cache` por 24 h e só é trocada quando a IA é chamada, então
  uma mudança lenta (alguém chegando aos poucos) acaba passando. Custa ~1,5 ms por câmera num quadro do substream
  (640×360) e só roda quando a ação executa: nada de laço, timer ou processo no servidor.
  - Pulada: nada vai ao provedor, não conta no limite, o passo termina "ok" com "pulada: quadro igual (x%)" e a
    resposta traz `skipped: true` e `data` nil (no caminho normal, `skipped: false`). Use `ia.skipped` na condição
    seguinte (ex.: "Se" com a expressão `ia.skipped` → parar antes do aviso, porque `ia.data` vem vazio).
  - Fica um `AiCall` com `status: "skipped"` ("Pulada (quadro igual)"), custo e tokens zero, provedor da ação (ou
    o padrão, ou `none`). Fora do gasto, do limite (`AiCall.charged`) e do card "Uso de IA"; Configurações → IA
    mostra "Puladas (quadro igual)" no mês ao lado de "Chamadas" e a linha na tabela de uso com selo neutro.
  - Exemplo da calçada: gatilho "Pessoa · Calçada" (`docs/cameras.md`, ponto do DVR) + "Pedir à IA" com a câmera
    da calçada e o pulo ligado. Para medir antes/depois (no `bin/rails dbconsole` do servidor):

    ```sql
    SELECT a.name, c.status, count(*), sum(c.cost)
      FROM ai_calls c JOIN automations a ON a.id = c.automation_id
     WHERE c.created_at >= now() - interval '7 days'
     GROUP BY a.name, c.status ORDER BY a.name, c.status;
    ```
- **`ai_data` "Gerar dados por IA"**: o mesmo, com o estado da casa antes do
  pedido (`Ai::PointContext`): os pontos escolhidos por ponto, área (do ponto
  ou do dispositivo) ou etiqueta, até 150, com valor, qualidade, há quanto
  tempo mudou e, com `history`, leituras, mínimo, máximo e média na janela.
  O "vigia de anomalia" e o "resumo da semana" do HA são automações do
  usuário com esta ação (e "Consultar dados" para o histórico), não código.

- **`stt` "Transcrever áudio"** (Lote 5): áudio por URL https ou anexo
  `/rails/active_storage/...`, idioma, provedor e modelo opcionais. Resposta
  `{text, provider, model}` (`{{ fala.text }}`), que pode ir para "Pedir à IA".
- **`tts` "Gerar fala"** (Lote 5): texto Liquid, voz, provedor e modelo
  opcionais. O áudio vira anexo com URL assinada que vale 1 dia (e é apagado
  depois). Resposta `{url, content_type, bytes, provider, model}`.

Simulação não chama a IA.

## Perguntar à casa

Sem tela própria (a `/perguntar` saiu do menu e das rotas em 14/11/2026, shell-sino): pergunta-se pelo
card `ask` do painel (`POST /perguntar/painel`; API `POST /api/v1/sites/:id/ask`), pela caixa
"Perguntar sobre este período" do **Diário** (web `POST /perguntar/diario` e app, issues#153: ver
"Contexto do Diário" abaixo) ou pelo "Falar com a casa" (o `Assist`, agente `local`, cai no `Ai::Ask`
quando nenhuma intenção casa). O contexto é o
estado de todos os pontos do local (até 150) e o resumo das últimas 6 horas. Só leitura: a IA não
executa comando nem grava nada; pedido de ligar/desligar recebe a explicação de que ali só se responde.
A resposta sai no idioma da tela (`I18n.locale`: pt-BR, en, es).

### Histórico (issues#135)

Com provedor de saída estruturada (`plugin.supports?(:structured)`), o "Perguntar à casa" também vê o
histórico ("o que aconteceu ontem à noite?", "quando o portão ficou sem sinal?", "por que a conta
subiu?") por **ferramentas só de leitura** (`Ai::Ask::Tools`), no padrão do `Assist::Llm`: o modelo
devolve `{say, calls:[{tool, args}]}`, o MA roda as chamadas e devolve o texto do resultado, sem a API
de ferramentas de um provedor só.

| Ferramenta | O que lê | Limites |
|---|---|---|
| `diario` | o Diário (`Logbook::Filter`: janela `from`/`to` ou `period`, busca `q`, `area`, `sources`) | até **30 dias** atrás (pedido mais antigo é cortado e a resposta diz isso); até **40** itens, uma linha curta cada (hora local · título · estado · detalhe, ~120 caracteres) |
| `conexao` | o mesmo Diário, só as fontes `quality` (caiu/voltou) e `commands` do ponto buscado | `q` obrigatório; nenhum ponto casou: "ponto não encontrado" e até 5 nomes parecidos (`Search::Match`) |
| `energia` | `EnergyUse`: dia, semana ou mês **correntes** (`report`, contra o mesmo trecho do anterior) ou um **mês fechado** `AAAA-MM` de até **12 meses** atrás contra o mês anterior (`cost_between`, rollups de hora, nunca `readings` cru) | até 10 aparelhos de maior variação, os totais e as `anomalies` da última hora; sem medidor: "sem medição"; sem tarifa: só kWh e a dica de configurar a tarifa em Energia |

Horas sempre no fuso do local (`site.timezone`). Janela sem itens: "nenhum registro", e a IA diz que não
houve registro, sem inventar.

- **Voltas:** no máximo 3 (`Ai::Ask::ROUNDS`) e 5 chamadas de ferramenta por volta (`CALLS`); na
  última, o modelo responde com o que tiver. Pergunta sobre o estado atual sai em 1 volta, sem ferramenta.
- **Custo:** cada volta é um `Ai::Request` (um `AiCall`, conta no limite do mês). A 1ª volta mantém a
  origem de quem chama (`pergunta`, ou `voz` se vier assim); as voltas depois de uma ferramenta usam a
  origem **`historico`** ("Perguntar sobre o histórico", separada em Configurações → IA → uso). Limite
  estourado: a mensagem de limite de sempre (503 na API, erro no card). Prompt, resultado de ferramenta
  e resposta nunca vão para o log nem para o `AiCall`.
- **Papel:** `Ai::Ask.response(role:)` recebe o papel de quem pergunta no local (card web e API:
  `site.role_for(current_user)`; Assist: `ctx.role`, que cobre a pessoa e o satélite). Chave de
  integração (`ServiceApiKey`) usa o papel mínimo, `guest`, nunca o de quem a emitiu. As fontes vêm de
  `Logbook.sources_for(role)` (Cadastro só técnico+), e as **Entradas** (`logins`, dado pessoal) ficam
  fora para todos os papéis, inclusive o dono.
- **Sem saída estruturada** (ex.: Ollama): a chamada é a de antes, só texto e sem histórico. Resposta
  estruturada inválida (JSON quebrado ou fora do formato) refaz a pergunta **uma vez** nesse caminho.
- **Contrato:** a API continua `{answer, provider, model}` (`answer` = o `say` final; `provider`/`model`
  da última volta). O app não muda. O agente `llm`/`local_llm` do Assist segue no `Assist::Llm`.

Spec: `spec/services/perguntar_historico_spec.rb` e `spec/requests/perguntar_historico_spec.rb`
(provedor falso por `stub_const`).

### Contexto do Diário (issues#153)

`Ai::Ask.response(logbook:)` recebe o `Logbook::Filter` do Diário aberto (web: os parâmetros da tela;
API: `period`, `from`, `until`, `area_id`, `device_id`, `point_id`, `user_id`, `q`, `sources[]`, os nomes
do `GET logbook`, todos opcionais). `Ai::Ask::Tools::Scope` faz dele:

- **uma frase no prompt**, no fuso do local ("A pessoa está vendo o Diário de 29/11 10:00 a 06/12 10:00,
  filtrado por área Sala, busca \"portão\"…");
- **o padrão do `diario` e da `conexao`**: sem `from`/`to`/`period`, a janela da tela; sem `q`/`area`, a
  área, o aparelho, o ponto e a busca dela; sem `sources`, os tipos dela; a pessoa filtrada vale no
  `diario`. A IA consulta fora disso passando outra janela ou `{"filtros": false}`.
- **30 dias**: janela maior (1 ano, datas próprias) vira os últimos 30 dias dela, e a frase e o
  resultado dizem o corte; o alcance da consulta vai até o início dessa janela.
- Só o que é do local (área, aparelho, ponto e pessoa de outro local são ignorados) e só as fontes do
  papel, nunca as Entradas nem a Segurança (`Tools::HIDDEN`). Valor inválido cai no padrão do filtro.

Sem o contexto, o prompt é o de antes (card do painel, voz e chave de integração não mudam). Spec:
`spec/requests/perguntar_diario_spec.rb`.

## Diagnóstico do resumo diário (origem `resumo`, issues#137)

O `DigestDiagnosisJob` (5:10, fila `slow`) faz **uma chamada por local por dia** nas instalações com
`ai.diagnosis_enabled`, pelo `Ai::Request` com `source: "resumo"` (em `Ai::Request::BACKGROUND`: espera e tempo
de segundo plano), `site:`, `schema:` e o limite do `Ai::Budget`, com o provedor padrão. A resposta é estruturada:
`readings` (até 3) com `text`, `subject_type` (point|device|server), `subject_id` e `confidence`
(baixa|média|alta); o prompt pede linguagem de hipótese e nunca ordem de acionar aparelho. Vai ao provedor só o
JSON dos fatos agregados do local (`Notifications::DailyDiagnosis::Facts`): id e nome de pontos e aparelhos
(nome pelo `Sensitive.scrub`), contagens de quedas e voltas por faixa de 2 h em 24 h e 7 dias, comandos com
falha ou pulados, regra e severidade dos achados da Saúde (sem o texto do achado, que pode ter IP), e a
temperatura e a última queda do servidor. **Não vai**: IP, MAC, URL, endereço, usuário, e-mail, coordenada,
credencial nem quadro de câmera. O `AiCall` fica como os outros (sem prompt nem resposta). Detalhes e
quando a parte some em `docs/push.md`, "Resumo diário".

## Sugerir de-para do kit (origem `kit`, issues#151)

O botão **Sugerir com IA** da prévia de um kit (`docs/pacotes.md`, "Sugerir com IA") e o `ai_suggest: true` de
`POST /api/v1/sites/:id/packages/preview` chamam o `Packages::KitSuggest`: **uma chamada por clique**, nunca ao abrir a
prévia, pelo `Ai::Request` com `source: "kit"`, `site:`, tempo limite de 30 s, `max_tokens` de 2.000 + 500 por papel
(até 8.000), saída estruturada quando o provedor tem (`schema` {papel → referência | lista | null}; sem ela, o formato
vai no texto) e o limite do `Ai::Budget` (conta no gasto e no uso, como as outras origens). O `AiCall` nasce `ok`,
`error` ou `blocked`.

**Vai ao provedor**: o nome e a descrição do kit; cada papel com a chave, o rótulo, a dica, o tipo, se é obrigatório, o
filtro do manifesto (capacidade, classe, unidade) e as referências que aceita; e as opções, **cada ponto ou área uma
vez só**, com uma referência curta (`p1`, `a1`), o nome que a tela mostra (ponto · aparelho) e a área, com os nomes
passados pelo `Sensitive.scrub`. **Não vai**: id real, endereço, IP, MAC, URL, credencial, token, nada de
`Sensitive::KEYS`, nem o valor atual do ponto. A resposta só vale entre as opções de cada papel (o resto é
descartado); sem IA, limite, falha, resposta fora do formato ou local na sombra (`Shadow.block!`), a prévia segue com
a sugestão por palavras e um aviso. A IA nunca instala nem liga nada.

## Como ligar (o usuário)

1. Pegue uma chave no provedor (ex.: console.anthropic.com → API keys).
2. Em Configurações → IA, cole no cartão do provedor, salve e toque em
   "Testar conexão".
3. Escolha o provedor padrão e um limite do mês (ex.: US$ 5).
4. Numa automação, use "Pedir à IA" ou "Gerar dados por IA".

Nunca há chave no repositório, no `.env` do servidor ou no log.

## Fora desta fase

No "Perguntar à casa", ferramentas que comandam ou gravam (ele é só leitura;
quem age é o `Assist::Llm`) e conversa com memória das falas anteriores.
