# Revisão de segurança

O Minha Automação roda na casa e na empresa dos clientes do integrador, exposto pelo túnel, e
comanda portão, sirene, fechadura e câmera. Esta revisão é feita com olhar de quem ataca, em quatro
partes, e este arquivo é o escopo, o ambiente, o checklist e o que já foi corrigido ou aceito.
Também serve de escopo para um pentester de fora, se um dia for contratado.

**Público x privado.** O repositório é aberto (Apache 2.0). Aqui só entra o que já foi **corrigido**
(com o spec) ou **aceito** (com o motivo), sem receita de exploração. Achado ainda aberto, e o
veredito sobre o primeiro cliente, ficam no registro privado `minha-infra/runbooks/minha-automacao-seguranca.md`.

## Escopo

Alvo: o software do MA (web, API `/api/v1`, `/cable`, OAuth, webhooks, MCP, supervisor dos
aplicativos e acesso remoto), numa **instância local de teste**. Caixa-preta (pedidos HTTP como quem
está de fora) e caixa-branca (leitura do código e spec de request).

Fora do escopo: rede local e segurança física do cliente (Wi-Fi, roteador, Tuya/Zigbee na LAN; vira
guia de instalação do integrador), o app Flutter (só muda se um achado da API exigir) e contratação de
pentester humano.

## Regras do teste

- Alvo é **só** a instância local criada pelo `seguranca:ambiente` (abaixo).
- **Nunca** a casa do usuário (`hdx-ma`), aparelho real, nem a demonstração da VPS
  (`minhaautomacao.minhasuite.com`, onde está a conta do revisor da Play).
- Nada de comando em ponto crítico real: os pontos do ambiente são virtuais.
- Nada de DoS nem carga contínua (o servidor da casa superaquece; e DoS não é objeto desta revisão).
- Nenhum segredo real em docs, specs ou na tarefa do ambiente: senhas de dev e chaves geradas na hora.

## Condição para o primeiro cliente

Nenhum achado **crítico ou alto aberto** nas partes 1 a 4 (túnel incluso). Médio e baixo podem seguir
em paralelo, cada um com decisão registrada (corrigir ou aceitar com motivo). O veredito fica no registro
privado.

## As quatro partes

| Parte | Cobre |
|---|---|
| 1 | Este escopo, o ambiente, o checklist, brakeman/bundler-audit/importmap e a rodada de **login e sessão** (senha, Google, passkey, 2FA, lembrar login, convite, troca e recuperação de senha, cadastro) |
| 2 | **Papéis por local e risco** (`SiteAuthorization`, guest..owner × normal/sensitive/critical, `expires_at`), **API** `/api/v1` (OWASP API Top 10: BOLA, BFLA, mass assignment), **`/cable`** e **chaves de serviço** (`ServiceApiKey`: `site_ids` + `scopes`) |
| 3 | **OAuth** da Alexa (`/oauth/autorizar`, `/oauth/token`, `/alexa/smart_home`) e do Google Smart Home (`/google/smart_home`), **webhooks** (`Api::V1::AutomationHooksController`, `MessengerWebhooksController`), **MCP** (`McpController`), **link de convidado** (`GuestLink`), **câmeras** (`Cameras::HlsToken`) e **supervisor** (socket do Docker, `SUPERVISOR_TOKEN`) |
| 4 | **Túnel e acesso remoto** (`RemoteAccess`, cloudflared, túnel SSH reverso, cabeçalhos de proxy, IP real), as correções que a parte 1 deixou para cá, reteste completo de 1 a 4 e relatório final |

## Ambiente de teste

Devcontainer do repo (`.devcontainer/docker-compose.yml`), sem compose novo. A tarefa recusa rodar em
produção e é idempotente: rodar de novo refaz as chaves e o vínculo da Alexa (os antigos caem).

```bash
# subir (pg 127.0.0.1:6299, app :4121)
docker compose -f .devcontainer/docker-compose.yml up -d
R() { docker compose -f .devcontainer/docker-compose.yml exec -T app bash -c "cd /app && $1"; }

# semear (mostra logins, chaves e o token da Alexa só no terminal)
R 'bin/rails db:prepare && bin/rails seguranca:ambiente'

# servidor (http://localhost:4121); https: suba atrás de um proxy local com X-Forwarded-Proto
R 'bin/rails tailwindcss:build && bin/rails server -b 0.0.0.0 -p 4121'

# zerar (apaga a instalação de teste inteira)
R 'bin/rails seguranca:zerar'
```

O que a tarefa cria (`lib/seguranca/ambiente.rb`), na instalação "Instalação de segurança (teste)":

| O quê | Detalhe |
|---|---|
| Pessoas | `seg.dono@teste.com` (owner), `seg.admin@teste.com` (admin), `seg.membro@teste.com` (member), `seg.convidado@teste.com` (member); senha de dev `12345678` |
| Locais | **Casa Seg**: membro `resident`, convidado `guest`. **Loja Seg**: membro `guest`, convidado `operator`. Dono e admin são owner em todos |
| Pontos | Casa Seg, aparelho virtual "Bancada de teste": `Luz normal` (normal), `Fechadura sensível` (sensitive), `Portão crítico` (critical) |
| Chaves | Uma `ServiceApiKey` por escopo (`read`, `command`, `write`), todas só da Casa Seg |
| Alexa | Um vínculo de teste (`ApiToken` client `alexa`) já trocado: o access sai no terminal |

Para testar o cadastro fechado, o ambiente já tem gente; para o cadastro aberto, `OPEN_SIGNUP=true`.

## Ferramentas

| Ferramenta | Comando | Resultado |
|---|---|---|
| brakeman | `bundle exec brakeman -q` | Parte 1 e parte 2 (06/12/2026): 0 alertas; 4 ignorados, todos com motivo no `config/brakeman.ignore` (psql sem shell no restore; TLS sem verificação só para aparelho da rede de casa com certificado próprio) |
| bundler-audit | `bundle exec bundle-audit check --update` | Parte 1: antes, alertas críticos e altos em rails 8.1.4, rack, puma, websocket-driver, mqtt, msgpack e addressable; depois da atualização (D1), **nenhum**. Parte 2 (06/12/2026, base de 04/12/2026, 1427 avisos): **nenhum** |
| importmap audit | `bin/importmap audit` | Nenhum pacote vulnerável |

Parte 3 (06/12/2026, issues#158): as três de novo, sem alerta (brakeman 0, bundle-audit e importmap
limpos), e o rspec inteiro verde com cobertura de 96%.

Parte 4 (06/12/2026, issues#159): brakeman 0 alertas; bundle-audit (base de 04/12/2026, 1427 avisos) e
importmap audit sem vulnerabilidade; rubocop limpo; rspec inteiro verde (2034 exemplos) com cobertura de 96%.

O bundler-audit está no grupo development/test; ainda não roda na CI (decisão separada: um aviso novo
travaria o deploy).

## Checklist

Base: OWASP ASVS 4 nível 2 (V2 autenticação, V3 sessão, V4 acesso, V13 API, V14 configuração) e OWASP
API Security Top 10 (2023), adaptados às superfícies do MA. Resultado: **ok**, **corrigido** (era
achado e foi corrigido nesta parte), **aceito** (com motivo na tabela de achados), **n/a**. Evidência: spec (`spec/requests/seguranca_login_spec.rb` = `SL`, item `Lx`) ou
comando. Parte 2: `spec/requests/seguranca_papeis_spec.rb` = `SP` (itens `P1`…`P7`) e
`spec/channels/seguranca_cable_spec.rb` = `SC` (itens `C1`…`C8`). Parte 4:
`spec/requests/seguranca_acesso_remoto_spec.rb` = `SR` (itens `R1`…`R7`).

### Parte 1: login e sessão

| # | Superfície | O que testar | Como | Resultado | Evidência |
|---|---|---|---|---|---|
| 1.1 | Login web e API | E-mail inexistente, senha errada e conta desativada respondem igual (texto, status e tempo) | request spec | corrigido (L1: o web não pagava o bcrypt) | SL L1 |
| 1.2 | Esqueci a senha (web e API) | Mesma resposta para conta que existe e que não | request spec | ok | SL L1 |
| 1.3 | Login web | Força bruta: `rate_limit` 10/min por IP em entrar, Google, código e passkey | request spec | ok; o IP é o real desde a parte 4 (S19) | SL L2, SR R1 |
| 1.4 | Login API | Força bruta: Rack::Attack 5/min por IP no login, signup, Google, esqueci e redefinir | request spec | ok; o IP é o real desde a parte 4 (S19) | SL L2, SR R1 |
| 1.5 | Login web e API | Trava por conta (além do IP) contra tentativa distribuída | leitura do código | aceito (A1) | — |
| 1.6 | Cadastro web, API e Google | Com a instalação em uso, ninguém de fora cria outra instalação | request spec | corrigido (S1) | SL L3 |
| 1.7 | 2FA | Senha sem código não cria sessão nem token | request spec | ok | SL L4 |
| 1.8 | 2FA × Google | O Google também pede o código (web e API) | request spec | ok | SL L4 |
| 1.9 | 2FA × refresh, convite | Refresh não é login; convite com e-mail de conta existente não entra nela | request spec | ok | SL L4 |
| 1.10 | 2FA | Código pendente vence em 5 min; código TOTP usado não vale de novo | request spec | ok | SL L4, `onda_a2_spec` |
| 1.11 | 2FA | Tentativas do código limitadas por conta | request spec | corrigido na parte 4 (S17) | SR R3 |
| 1.12 | 2FA × passkey | Passkey entra sem o código | leitura do código | aceito (A2) | — |
| 1.13 | Passkey | Desafio de uso único (web e API), assinatura, origem, RP e contador | request spec | ok | SL L5, `onda_a2_spec` |
| 1.14 | Passkey | Repetição da resposta fora do fluxo normal | request spec | corrigido na parte 4 (S18) | SR R4 |
| 1.15 | Desativar pessoa | Derruba sessão web, `ma_remember`, tokens do app, refresh e chave de integração | request spec | ok | SL L6 |
| 1.16 | Reativar pessoa | Sessões web antigas não voltam | request spec | corrigido na parte 4 (S16) | SR R2 |
| 1.17 | Trocar a senha (web e app) | Derruba os tokens do app (menos o do aparelho que trocou), a sessão de outro navegador e o `ma_remember` | request spec | corrigido (S2) | SL L7 |
| 1.18 | Redefinir pelo e-mail | Revoga os tokens; o link vale uma vez e 30 min | request spec | ok | SL L7 |
| 1.19 | Sair | A sessão de cookie deixa de valer no servidor | request spec | corrigido na parte 4 (S16) | SR R2 |
| 1.20 | Convite `/convite/:token` | Uso único; vence em 7 dias; guarda só o digest | request spec | ok | SL L8 |
| 1.21 | Convite | Aceite simultâneo do mesmo link | spec | corrigido na parte 2 (S7) | SP P7 |
| 1.22 | Cookies | `ma_remember` HttpOnly + SameSite=Lax; Secure (e sessão Secure) quando o pedido é https; por http na LAN continua entrando | request spec | corrigido (S3) | SL L9 |
| 1.23 | Telas de Segurança | CSRF: ligar/desligar 2FA, códigos, passkey e Google exigem o token do formulário | request spec | ok | SL L10 |
| 1.24 | Sessão web | Fixação: a sessão é refeita ao entrar (`reset_session`) | leitura do código | ok | `ApplicationController#sign_in!` |
| 1.25 | Senha | Mínimo 8, máximo 72 (bcrypt), sem lista de senhas vazadas | leitura do código | aceito (A3) | — |
| 1.26 | Ponte do app (`/entrar/ponte`) | Token assinado, 2 min, uso único; destino do redirecionamento | request spec | corrigido na parte 4 (S20) | `appweb_spec`, SR R5 |
| 1.27 | Dependências | Gems e pacotes JS sem falha conhecida | bundler-audit, importmap audit | corrigido (D1) | seção Ferramentas |
| 1.28 | Código | Análise estática | brakeman | ok | seção Ferramentas |

### Parte 2: papéis por local, API, /cable e chaves de serviço

| # | Superfície | O que testar | Como | Resultado | Evidência |
|---|---|---|---|---|---|
| 2.1 | Papéis por local (`SiteAuthorization`) | Sem papel = 404; ver viewer+; cadastro technician+; local e membros owner; leitor só nos controllers de painel; dono e administrador da empresa = owner em todos os locais | request spec com o ambiente, papel por papel | ok. Na API, papel baixo = 403; na web, papel baixo volta com o aviso de acesso negado e nada é feito (o padrão das telas), sem papel = 404 nas duas | SP P1 |
| 2.2 | Risco do ponto | normal guest+, sensitive operator+, critical resident+ em todo caminho de comando em nome de pessoa: web, API, `/cable` (`WsApi`), cena, script (inclusive ponto escolhido nos campos), lote do painel e voz (crítico nunca), automação (quem publica) | request spec e spec de canal | ok. Automação: publicar exige cadastro (technician+, acima do crítico) e o papel do risco, com confirmação no crítico. Alexa, Google e MCP: parte 3 | SP P2, SC C7, `experiencia_spec` (lote) |
| 2.3 | Papel vencido | `expires_at` vencido = sem acesso na web, na API e no `/cable` (nova assinatura e a já aberta) | request spec com `travel_to`, spec de canal | corrigido (S5: a assinatura já aberta seguia recebendo) | SP P3, SC C5, C6, C8 |
| 2.4 | API `/api/v1` | BOLA (id de outro local/instalação), BFLA (membro em rota de dono), mass assignment, paginação | request spec por padrão (tabela de rotas) e por achado; leitura de todos os controllers (lista abaixo) | corrigido (S6, S8); o resto ok | SP P4 |
| 2.5 | `/cable` | Conexão só com sessão ou access token válido (vencido, revogado, Alexa e chave de serviço recusados; pessoa desativada recusada); assinatura de stream de local sem papel | spec de canal | corrigido (S4, S5) | SC C1…C8 |
| 2.6 | `ServiceApiKey` | Fora de `site_ids` = 404; ação fora de `key_actions`/`scopes` = 403; vencida, revogada ou de pessoa desativada = 401; `command` com o papel do dono da chave × risco; `write` só em ponto virtual; chave não abre o `/cable` | request spec com as 3 chaves do ambiente | ok | SP P6, SC C2 |
| 2.7 | Pessoas e convites | Admin não promove a dono nem desativa; membro não muda papel; dono não é desativado por outro nem por si; convite nunca é de dono; aceite simultâneo | request spec (web e API) | corrigido (S7); o resto ok | SP P7 |

Controllers percorridos no item 2.4 (`app/controllers/api/v1/`, lidos um a um): alert_rules, alerts,
api_keys, areas, asks, assist, assist_custom_intents, assist_custom_responses, auth, automation (base
das primitivas), automation_hooks (parte 3), automation_runs, automations, base, bluetooth, bridges,
cameras, commands, companies, custom_health_checks, dashboards, detections, device_replacements,
devices, device_tokens, dev_tools, dhcp, health, history, integrator_reports, logbook, maps, me,
message_previews, mobile_devices, notifications, notify_rules, packages, people, point_links, points,
scenes, schedules, screens (repassa ao controller da web), scripts, search, since_last_visit,
site_helpers, site_memberships, sites, system_queue, talks e tuya_announces. Padrões conferidos: todo
`find` por id roda dentro da instalação (`acts_as_tenant`) e passa por `authorize_site!` (ou é da
própria pessoa, como notificações e sessões); rotas de dono e administrador com `require_owner!`/
`require_admin!`; `create`/`update` com `permit` explícito, sem `role`, `tenant_id`, `site_id`,
`user_id` nem `disabled_at`, e referência a ponto, cena ou área de outro local recusada na validação
do modelo; `per_page` com teto de 100 (`Pagy::DEFAULT[:limit_max]`).

### Parte 3: entradas de fora (OAuth, webhooks, MCP, convidado, câmeras, supervisor, saídas)

Evidência: `spec/requests/seguranca_oauth_spec.rb` = `SO`, `seguranca_webhooks_spec.rb` = `SW`,
`seguranca_mcp_spec.rb` = `SM`, `seguranca_convidado_spec.rb` = `SG`, `seguranca_cameras_spec.rb` = `SCM`,
`seguranca_saidas_spec.rb` = `SD`, `spec/services/safe_http_spec.rb` = `SH` e
`spec/services/supervisor_server_spec.rb` ("segurança (parte 3)") = `SUP`.

| # | Superfície | O que testar | Como | Resultado | Evidência |
|---|---|---|---|---|---|
| 3.1 | OAuth Alexa (`/oauth/autorizar`, `/oauth/token`) | `redirect_uri` só por igualdade exata; cliente de outra instalação recusado; código de uso único, 5 min, um só ganha em pedidos simultâneos; segredo pelo digest em tempo constante | request spec | corrigido (S9) | SO O1–O4 |
| 3.2 | `/alexa/smart_home` | Token só da Alexa (não vale na API, no `/cable`, no Google nem no MCP); só o local do vínculo; só o exposto; crítico só com a confirmação; papel x risco; vínculo desfeito, pessoa desativada ou sem papel param | request spec | ok | SO O5–O8 |
| 3.3 | Google Smart Home (`/google/smart_home`) | Mesmo que 3.1 e 3.2; cliente de um local não aceita código nem refresh de outro local; crítico pede confirmação; `DISCONNECT` revoga | request spec | corrigido (S13) | SO O9 |
| 3.4 | Webhook das automações | Token forte; 404 igual para inexistente e desligada; 10 KB (também em chunked); `rate_limit` por token; o corpo só vira `trigger.data` | request spec | ok | SW W1–W4 |
| 3.5 | Webhooks dos mensageiros (`/mensageiros/:id`) | Telegram pelo cabeçalho secreto, WhatsApp pela assinatura do app e pelo verify token, ntfy pelo segredo; sem credencial configurada, recusa; gateway HTTP não recebe; Ecowitt | request spec | ok; Ecowitt aceito (A6) | SW W5–W6 |
| 3.5b | Botão do push (`/push/resposta`) | Token assinado por aviso e pessoa, com validade; uma resposta só, inclusive em paralelo | request spec | ok | SW W7 |
| 3.6 | MCP (`POST /mcp`) | Revogado, pessoa desativada, sem local ou sem papel no local = 401; papel x risco por ferramenta (crítico nunca); outro local ou instalação; 256 KB | request spec | corrigido (S11) | SM M1–M4 |
| 3.7 | `GuestLink` (`/convidado/:token`) | Vencido ou revogado = 404; só widgets `guest: true`; nunca crítico, nem forjando `point_id`, comando ou valor; comando vira AuditEvent; link de um local não alcança outro; leitor não comanda | request spec | ok | SG G1–G5 |
| 3.8 | Câmeras (web e API) | Sem papel = 404 em quadro, ao vivo, MSE, HLS, linha do tempo, reprodução, falar e ajustes; leitor não fala; token HLS assinado, com validade, conferido de novo; `:file` só da lista; `pb_<hex>` só de quem abriu; limite por pessoa; senha fora de resposta, mensagem e log | request spec | corrigido (S15) | SCM C1–C6 |
| 3.9 | Supervisor | `:8099` só na rede interna; `SUPERVISOR_TOKEN` obrigatório e em tempo constante; só containers com o label; apps do sistema só reiniciar e log; terceiro sem `cap_add`, `sysctls`, devices, porta baixa nem rede do host; opção do pedido não vira caminho nem parâmetro do Docker; tela só do Dono, com AuditEvent | spec + leitura | corrigido (S12); terceiros aceito (A8) | SUP1–SUP5, `resto_supervisor_spec` |
| 3.10 | `SafeHttp` | 127/8, 10/8, 172.16/12, 192.168/16, 169.254/16, 0/8, `::1`, `fc00::/7`, `fe80::/10`, IPv4 dentro do IPv6, IP em decimal/octal/hex, DNS que devolve interno ou muda (conexão presa ao IP checado), redirect para dentro | spec | corrigido (S14) | SH |
| 3.11 | Saídas para endereço digitado | Clientes HTTP de endereço digitado pelo `SafeHttp`; os da rede local conectam em IP privado por natureza; demonstração com o cadastro fechado | spec + leitura | corrigido (S10); rede local aceito (A9) | SD D1–D3 |

### Parte 4: túnel, acesso remoto e reteste

| # | Superfície | O que testar | Como | Resultado | Evidência |
|---|---|---|---|---|---|
| 4.1 | IP real | Os limites contam o IP de quem está do outro lado do túnel; pela LAN, `X-Forwarded-For` não troca nem zera o contador; dois clientes atrás do mesmo proxy têm contadores separados | request spec e pedido ao vivo pela LAN | corrigido (S19) | SR R1 |
| 4.2 | `RemoteAccess` | Ver: administrador; ligar/desligar: só o dono; token cifrado (`seal`), fora da tela e do log; `/system/remote` do supervisor só com `SUPERVISOR_TOKEN` e só na rede interna | request spec + leitura | ok | SR R6, SUP1 |
| 4.3 | Cabeçalhos | HSTS atrás do túnel com `FORCE_SSL=false`; X-Frame-Options, nosniff e Referrer-Policy do Rails; `force_ssl` na demonstração e na central; CSP | request spec e curl local | corrigido (S21); CSP aceito (A11) | SR R7 |
| 4.4 | cloudflared (perfil `tunnel` e o do supervisor) | Imagem fixa, sem porta no host, token só no `.env` ou cifrado no banco; o que ele alcança na rede do compose | leitura | aceito (A12) | — |
| 4.5 | Túnel SSH reverso (servidor da casa) | Só chave, sem senha nem shell, encaminhamento só para a porta do Rails; supervisor, go2rtc, Zigbee2MQTT, Mosquitto e Postgres fora do alcance | leitura da configuração | ok | — |
| 4.6 | Sessão web | Sair revoga a sessão no servidor; desativar, reativar e trocar a senha revogam todas; cookie de antes da atualização entra uma vez | request spec | corrigido (S16) | SR R2 |
| 4.7 | Reteste | Todos os itens das partes 1 a 3 de novo (abaixo) | spec + ferramentas + pedido ao vivo | ok | rspec inteiro |

**Reteste (06/12/2026).** Specs de todas as partes rodadas juntas no rspec inteiro, verdes: login e sessão
(SL L1–L10), papéis e API (SP P1–P7), `/cable` (SC C1–C8), OAuth da Alexa e do Google (SO O1–O9), webhooks e
botão do push (SW W1–W7), MCP (SM M1–M4), convidado (SG G1–G5), câmeras (SCM C1–C6), saídas (SD D1–D3),
`SafeHttp` (SH), supervisor (SUP1–SUP5) e túnel e sessão (SR R1–R7). Ao vivo, no ambiente do
`seguranca:ambiente` com o Puma local, `script/seguranca/reteste.sh` (login e Sair com cookie copiado, Sair
noutro navegador, papel no acesso remoto, IP real pela LAN e atrás de proxy, cabeçalhos por https e por http,
ponte do app, token do app depois do Sair, chave inválida e cadastro fechado): todos os itens ok.

## Achados corrigidos ou aceitos

| Id | Superfície | Gravidade | Estado | O que era e o que mudou | Evidência |
|---|---|---|---|---|---|
| S1 | Cadastro (web, API, Google) | crítica | corrigido | Com a instalação em uso, qualquer pessoa que chegasse ao servidor criava outra instalação e virava dona dela. Agora, depois do primeiro dono, conta nova só por convite (`Signup`); `OPEN_SIGNUP=true` reabre (instância de teste; a demonstração fecha desde a S10) | SL L3 |
| S2 | Troca de senha | alta | corrigido | Trocar a senha não derrubava os tokens do app em outros aparelhos. Agora derruba (web: todos; app: menos o do aparelho que trocou). Vínculos de integração (Alexa, Google Home, MCP) e chaves de serviço seguem; redefinir pelo e-mail derruba todos os tokens | SL L7 |
| S3 | Cookies | média | corrigido | `ma_remember` e a sessão saíam sem Secure pelo túnel (o servidor da casa roda com `FORCE_SSL=false`). Agora Secure quando o pedido é https; por http na LAN, sem (senão o login quebra) | SL L9 |
| L1 | Login web | baixa | corrigido | E-mail inexistente respondia mais rápido que senha errada | SL L1 |
| D1 | Dependências | crítica (gems) | corrigido | Rails 8.1.4.1, rack 3.2.9, puma 8.1.4, websocket-driver 0.9.2, mqtt 0.7.0, msgpack 1.8.7, addressable 2.10.0 | `bundle-audit check` |
| A1 | Login | média | aceito | Sem trava por conta (só por IP): travar por e-mail deixaria qualquer um trancar o dono ou a conta do revisor da Play | — |
| A2 | 2FA × passkey | baixa | aceito | Passkey entra sem o código: ela já é posse + biometria/PIN (mesma decisão dos grandes provedores) | — |
| A3 | Senha | baixa | aceito | Sem consulta a lista de senhas vazadas: a instalação não depende de serviço de fora para entrar; mínimo 8 | — |
| A4 | Cadastro e convite | baixa | aceito | Convite e cadastro (demo) avisam quando o e-mail já existe: sem isso a pessoa não sabe por que não entra; o caminho tem limite por IP | — |
| S4 | `/cable` pela sessão web | alta | corrigido (parte 2) | A conexão pela sessão web não conferia se a pessoa estava desativada, e pela conexão dava para comandar ponto (`WsApi`). Agora pessoa desativada é recusada, como no token do app | SC C3 |
| S5 | `/cable` já conectado | alta | corrigido (parte 2) | A conexão aberta antes de desativar a pessoa, ou de o papel vencer ou sair, seguia recebendo o tempo real e, no `ApiChannel`, comandando. Agora desativar derruba as conexões da pessoa, cada comando do `ApiChannel` relê a pessoa, e as assinaturas são conferidas de novo a cada minuto (o stream do local sem papel para) | SC C4, C6, C8 |
| S6 | Anúncios Bluetooth e DHCP | média | corrigido (parte 2) | `POST /bluetooth/advertisements` e `/dhcp/leases` são do serviço (chave `write`), mas aceitavam o token do app de qualquer papel, e um anúncio forjado vira leitura de sensor ou sugestão de aparelho. Agora: Bluetooth com a chave ou técnico+ no local; DHCP com a chave ou administrador | SP P4 |
| S7 | Convite | baixa | corrigido (parte 2) | Dois aceites do mesmo link ao mesmo tempo podiam criar duas contas. Agora o convite fica travado na transação e o segundo aceite vê o link usado | SP P7 |
| S8 | Dispositivo | baixa | corrigido (parte 2) | `battery_point_id` aceitava ponto de outro local (o resumo da bateria lia esse ponto). Agora precisa ser do mesmo local | SP P4 |
| S9 | OAuth (`/oauth/token`) | média | corrigido | O código de autorização era conferido e só depois marcado como usado: dois pedidos ao mesmo tempo com o mesmo código podiam sair com dois tokens. Agora a marca é um UPDATE condicional (`ApiToken.claim_code!`) e só um ganha. Vínculos já feitos não mudam | SO O3 |
| S10 | Demonstração da VPS | média | corrigido | Subia com o cadastro aberto na rede dos outros produtos da VPS, e uma casa nova cadastra integrações da rede local, que conectam em IP privado por natureza. Agora `OPEN_SIGNUP: "false"` fixo no `docker-compose.demo.yml`; a conta do revisor da Play já existe e continua entrando | SD D2–D3 |
| S11 | MCP | média | corrigido | O token seguia aceito depois que quem o criou perdeu o papel no local (removido ou vencido), e a leitura do estado (`get_live_context`) continuava. Agora o token só vale com papel no local | SM M1 |
| S12 | Aplicativos de terceiros | média | corrigido | O manifesto de terceiro podia pedir uma porta serial/USB do servidor (opção `device`). Agora é recusado na loja e no supervisor, como `cap_add`, `sysctls` e porta baixa | SUP4 |
| S13 | Google Home (`/oauth/token`) | baixa | corrigido | O cliente do Google de um local aceitava código ou refresh emitido para outro local da mesma instalação. Agora o token precisa ser do local do cliente | SO O9 |
| S14 | `SafeHttp` | baixa | corrigido | IPv6 com IPv4 dentro (compatível `::a.b.c.d`, `::ffff:0:a.b.c.d`, NAT64 `64:ff9b::/96`) e `fec0::/10` não estavam na lista; no redirect para outro host, `Authorization`, `Cookie` e `X-Api-Key` iam junto. Agora bloqueados e retirados | SH |
| S15 | Câmeras | baixa | corrigido | Erro de câmera de nuvem podia trazer o endereço com usuário e senha na mensagem da tela e no log. Agora a credencial sai mascarada (`Drivers::Go2rtc.redact`) | SCM C6 |
| A5 | `/cable` | baixa | aceito | A assinatura aberta é conferida de novo a cada minuto: quem perde o papel (vencido ou tirado) ainda pode receber até um minuto de avisos de mudança de estado. Comando e pessoa desativada valem na hora | SC C6, C8 |
| A6 | Webhook da estação Ecowitt | baixa | aceito | O protocolo da Ecowitt não tem segredo: a primeira `PASSKEY` (derivada do MAC) fica gravada e outra é recusada. O webhook só grava leituras de clima, sem comando, e o endereço leva o id aleatório da integração | SW W6 |
| A7 | Webhook das automações | baixa | aceito | O token vai no caminho da URL (padrão de webhook; quem chama não manda cabeçalho). É aleatório de 32 caracteres, regenerável na tela, e o corpo só vira `trigger.data` | SW W1 |
| A8 | Aplicativos de terceiros | baixa | aceito | Repositórios de terceiros continuam liberados, só para o Dono e com AuditEvent: o produto é aberto e o dono decide o que roda no servidor dele. A garantia é do supervisor: imagem por digest e manifesto sem privilégio no Docker (S12) | SUP4 |
| A9 | Integrações da rede local | média | aceito | Drivers da rede local (LanHttp, ONVIF, ISAPI, Shelly, ESPHome, Modbus, Tuya local, miIO, Cast, ADB e afins) conectam em IP privado por projeto e não passam pelo `SafeHttp`; a liberação `http_allow` do dono também abre faixa interna. Num servidor de casa ou empresa é o uso esperado; onde a rede tem outros serviços (a demonstração), o cadastro fica fechado (S10) | SD D1 |
| S16 | Sessão web | média | corrigido (parte 4) | Sair só apagava os cookies do navegador, e a sessão copiada continuava valendo; reativar a pessoa devolvia os navegadores antigos. Agora cada sessão web tem registro no servidor (`WebSession`, só o digest do token): Sair revoga a do navegador (os outros aparelhos seguem); desativar, reativar e trocar ou redefinir a senha revogam todas. Cookie de antes da atualização entra uma vez e ganha registro | SR R2 |
| S17 | 2FA | média | corrigido (parte 4) | O código só tinha limite por IP. Agora também por pessoa (`Mfa::Attempts`): 10 errados em 15 min, de qualquer IP, recusam o código por 15 min na web e na API (429 igual ao do limite por IP), com aviso à pessoa e aos donos. Só o passo do código trava: senha e passkey seguem | SR R3 |
| S18 | Passkey | baixa | corrigido (parte 4) | Na web o desafio ia no cookie da sessão; na API, ler e apagar não era atômico. Agora o desafio fica no servidor (2 min, só o id sai) e é consumido uma vez, inclusive em pedidos simultâneos | SR R4 |
| S19 | IP real | baixa | corrigido (parte 4) | Pela rede local dava para mandar `X-Forwarded-For` e trocar de "IP" a cada tentativa nos limites. Agora só proxy de `TRUSTED_PROXIES` (padrão: loopback + rede do Docker) diz o IP, e o Rack::Attack conta pelo mesmo IP do Rails (docs/remote-access.md) | SR R1 |
| S20 | Ponte do app | baixa | corrigido (parte 4) | `/entrar/ponte` redirecionava para qualquer URL absoluta. Agora só para o host do pedido, o `APP_HOST` ou o do acesso remoto da instalação; o resto vai para o início | SR R5 |
| S21 | Cabeçalhos no túnel | baixa | corrigido (parte 4) | O servidor da casa roda com `FORCE_SSL=false` (atende http na LAN) e não mandava HSTS pelo túnel. Agora manda quando o pedido chega por https | SR R7 |
| A10 | Google × 2FA | baixa | aceito | Entrar com o Google vincula a conta Google antes de pedir o código: quem controla o Google com o e-mail verificado da pessoa já controla o e-mail e a recuperação, e sem o código não entra | — |
| A11 | Cabeçalhos | baixa | aceito | Sem Content-Security-Policy por enquanto: as páginas carregam só os próprios scripts (importmap) e o botão do Google; X-Frame-Options, nosniff e Referrer-Policy já saem do Rails. A CSP entra primeiro em modo de relatório, para não quebrar tela | SR R7 |
| A12 | cloudflared | baixa | aceito | O cloudflared fica na rede do compose e alcança os outros serviços; o que ele publica é a rota que o dono configura na conta Cloudflare dele, e quem controla essa conta já controla o DNS e o TLS do endereço | — |

## Efeitos das correções da parte 1

- **App logado nos celulares:** nada cai na atualização. Só quem trocar a senha depois dela vê os
  outros aparelhos pedirem login de novo (é o motivo da correção).
- **Revisor da Play:** a conta da demonstração entra por e-mail e senha, que não mudou; a demonstração
  subia com `OPEN_SIGNUP=true` (criar conta lá continuava); desde a parte 3 sobe fechada (S10).
- **Servidor da casa por http na LAN:** cookies sem Secure, o login continua (spec SL L9).
- **Instalação de cliente:** a tela de entrar não mostra mais "Criar conta" depois do primeiro dono;
  gente nova entra pelo convite (Configurações → Pessoas).

## Efeitos das correções da parte 2

- **App logado nos celulares e a demonstração do revisor:** nada muda para quem tem papel. O `/cable`
  só fecha para pessoa desativada; respostas novas só aparecem em acesso indevido.
- **Pessoa desativada:** além do login, cai na hora do tempo real (web e app) e não comanda pela
  conexão que estava aberta.
- **Visitante com validade:** quando o papel vence, a tela aberta para de receber o tempo real em até
  um minuto (A5).
- **`ble-scanner` e `dhcp-watch`:** seguem com a chave de integração `write`, como antes. Quem mandava
  anúncio com o login de uma pessoa comum passa a receber 403.

## Efeitos das correções da parte 3

- **Alexa e Google Home já vinculados:** nada cai. A troca de código e o refresh seguem iguais; só o
  código usado duas vezes em paralelo e o código de outro local deixam de valer.
- **MCP:** token de quem saiu do local ou teve o papel vencido passa a dar 401 (é a correção). Com o
  papel de volta, o mesmo token volta a valer.
- **Demonstração da VPS:** não se cria mais conta lá. O revisor da Play entra com a conta que já existe;
  a casa de demonstração é criada à mão pelo script de operação, não pelo cadastro.
- **Aplicativo de terceiro com porta serial/USB:** não instala mais e, se já estivesse instalado, some
  da lista do supervisor (o container continua; o Dono remove pelo Docker). Os apps do catálogo do
  produto (Zigbee2MQTT etc.) não mudam.
- **Chamar HTTP e afins:** redirect para outro host chega sem `Authorization`/`Cookie`; quem dependia
  disso passa a chamar o endereço final direto.

## Efeitos das correções da parte 4

- **Quem já está logado:** ninguém cai na atualização. A sessão e o `ma_remember` de antes ganham registro
  no primeiro pedido (até 30 dias depois do primeiro registro da instalação; depois disso, o lembrado já venceu).
- **Sair:** derruba só este navegador, de verdade (o cookie copiado não entra mais). O tablet da parede e o
  celular seguem.
- **Desativar, reativar e trocar a senha:** todos os navegadores da pessoa pedem login de novo. Quem trocou a
  própria senha na web continua logado ali.
- **Zerar os dados:** os outros navegadores pedem login de novo; quem zerou segue.
- **App:** nada muda no contrato. O código do 2FA travado responde 429 com o mesmo corpo do limite por IP.
- **Proxy na frente do MA fora da rede do Docker** (outra faixa de rede, um balanceador): a faixa dele entra em
  `TRUSTED_PROXIES`, senão os pedidos saem todos com o IP do proxy e travam juntos no limite.

## Avisos de acesso incomum (issues#147)

O `SecurityWatch` avisa dono e administradores (e, no login, a própria pessoa) quando o acesso foge do
padrão. **Só avisa**: nunca barra, atrasa nem muda a resposta de login, requisição ou comando, e erro dentro
dele é logado (`[security]`) e engolido. Cada alerta vira:

- um aviso pelo `Notifier` (in-app + push), `kind: "sistema"`, `data["tag"] = "seguranca:<regra>"` e um link
  útil, sem prioridade crítica (não fura silêncio);
- um `AuditEvent` `security.<regra>` com o meio, o IP, a família do aparelho ou o nome da chave (nunca token
  nem senha). O Diário mostra na fonte **Segurança** (todos os locais da instalação, só dono e administradores;
  a IA não lê esta fonte) e o resumo do integrador leva só a contagem das últimas 24 h (`security_24h`).

| Regra | Quando avisa | Padrão | Quem recebe |
|---|---|---|---|
| `security.new_login` | Entrada (web: senha, Google, passkey, código das duas etapas, ponte do app, cadastro, convite, primeira configuração; API: login, Google, passkey, cadastro) de rede + aparelho nunca vistos para a pessoa | a primeira entrada só aprende | a pessoa + dono e administradores (quem já é administrador recebe só um) |
| `security.failed_logins` | Senha ou código errado (web e API) pelo mesmo e-mail ou pelo mesmo IP | 5 em 15 min, um aviso por janela | conta existente: a pessoa + dono e administradores; só o IP: dono e administradores, **só** em servidor com uma instalação (na demonstração, só o log) |
| `security.api_key` | Chave de integração usada de rede nova, ou de novo depois de muito tempo parada | 30 dias; o primeiro uso só aprende | dono e administradores |
| `security.command_burst` | Comandos em pontos de risco crítico pelo mesmo autor (a pessoa, ou a chave quando veio por `X-Api-Key`); automação não conta | 5 em 2 min, um aviso por janela | dono e administradores |

**Ajustes** (sem tela, por enquanto): `tenants.settings["security"]` com qualquer destes inteiros positivos,
o resto fica no padrão: `failed_logins_limit`, `failed_logins_window_min`, `api_key_idle_days`,
`command_burst_limit`, `command_burst_window_s`.

**O que é guardado.** Só digests HMAC (com o `secret_key_base`) das marcas conhecidas: na pessoa
(`users.security_marks`), rede + família do aparelho; na chave (`service_api_keys.security_networks`), a rede.
As 20 mais recentes de cada uma. Rede = prefixo `/24` no IPv4 e `/64` no IPv6; família = navegador + sistema
pelo User-Agent na web (sem versão: atualizar o navegador não avisa) ou o `device_name` que o app manda. As
contas e chaves que já existiam no dia da atualização começam sem marca e só aprendem. Os contadores (falhas e
rajada) ficam no `Rails.cache` e se perdem num reinício (aceito para janelas curtas). Refresh do token do app e
o cookie lembrado (`ma_remember`) não são entrada nova; trocar a própria senha na web também não.

**IP de quem está do outro lado.** É o `request.remote_ip`, que só segue o `X-Forwarded-For` quando a conexão
vem de um proxy de `TRUSTED_PROXIES` (ver "IP real", parte 4: padrão loopback + `172.16.0.0/12`, a rede do
Docker por onde chegam o cloudflared da casa e o Caddy da demonstração). Pela LAN (`10/8`, `192.168/16`) o IP é
o da conexão e o cabeçalho é descartado.

**Limites conhecidos.**

- Quem já está **dentro da rede do Docker** (um aplicativo instalado em Configurações → Aplicativos, ou um
  pedido do próprio servidor pela porta publicada quando o Docker usa o `docker-proxy`, como no IPv6) chega por
  `172.16.0.0/12` e pode dizer o IP que quiser. Não dá para separar pela origem sem tirar o cloudflared da mesma
  faixa; aceito, porque é código que roda no próprio servidor.
- Rede móvel troca muito de prefixo: o mesmo celular no 4G pode avisar mais de uma vez nos primeiros dias, até
  as redes de costume entrarem na lista. O ajuste é pela janela, não pela regra.
- Sem geolocalização (cidade/país): o aviso traz o IP para a pessoa decidir se foi ela.
- Trocar o `secret_key_base` zera o reconhecimento (as marcas viram desconhecidas) e cada pessoa recebe um aviso
  na próxima entrada.
