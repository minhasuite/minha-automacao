# Revisão de segurança

O Minha Automação roda na casa e na empresa dos clientes do integrador, exposto pelo túnel, e
comanda portão, sirene, fechadura e câmera. Esta revisão é feita com olhar de quem ataca, em quatro
partes, e este arquivo é o escopo, o ambiente, o checklist e o que já foi corrigido ou aceito.
Também serve de escopo para um pentester de fora, se um dia for contratado.

**Público x privado.** O repositório é aberto (Apache 2.0). Aqui só entra o que já foi **corrigido**
(com o spec) ou **aceito** (com o motivo), sem receita de exploração. Achado ainda aberto fica no
registro privado `minha-infra/runbooks/minha-automacao-seguranca.md`; no checklist abaixo ele aparece
só como "pendente parte N", a parte em que a correção entra.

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
em paralelo, cada um com decisão registrada (corrigir na parte N ou aceitar com motivo).

## As quatro partes

| Parte | Cobre |
|---|---|
| 1 | Este escopo, o ambiente, o checklist, brakeman/bundler-audit/importmap e a rodada de **login e sessão** (senha, Google, passkey, 2FA, lembrar login, convite, troca e recuperação de senha, cadastro) |
| 2 | **Papéis por local e risco** (`SiteAuthorization`, guest..owner × normal/sensitive/critical, `expires_at`), **API** `/api/v1` (OWASP API Top 10: BOLA, BFLA, mass assignment), **`/cable`** e **chaves de serviço** (`ServiceApiKey`: `site_ids` + `scopes`) |
| 3 | **OAuth** da Alexa (`/oauth/autorizar`, `/oauth/token`, `/alexa/smart_home`) e do Google Smart Home (`/google/smart_home`), **webhooks** (`Api::V1::AutomationHooksController`, `MessengerWebhooksController`), **MCP** (`McpController`), **link de convidado** (`GuestLink`), **câmeras** (`Cameras::HlsToken`) e **supervisor** (socket do Docker, `SUPERVISOR_TOKEN`) |
| 4 | **Túnel e acesso remoto** (`RemoteAccess`, cabeçalhos de proxy, IP real), reteste completo de 1 a 3 e relatório final |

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

| Ferramenta | Comando | Resultado (06/12/2026) |
|---|---|---|
| brakeman | `bundle exec brakeman -q` | 0 alertas; 4 ignorados, todos com motivo no `config/brakeman.ignore` (psql sem shell no restore; TLS sem verificação só para aparelho da rede de casa com certificado próprio) |
| bundler-audit | `bundle exec bundle-audit check --update` | Antes: alertas críticos e altos em rails 8.1.4, rack, puma, websocket-driver, mqtt, msgpack e addressable. Depois da atualização (D1): **nenhum** |
| importmap audit | `bin/importmap audit` | Nenhum pacote vulnerável |

O bundler-audit está no grupo development/test; ainda não roda na CI (decisão separada: um aviso novo
travaria o deploy).

## Checklist

Base: OWASP ASVS 4 nível 2 (V2 autenticação, V3 sessão, V4 acesso, V13 API, V14 configuração) e OWASP
API Security Top 10 (2023), adaptados às superfícies do MA. Resultado: **ok**, **corrigido** (era
achado e foi corrigido nesta parte), **aceito** (com motivo na tabela de achados), **n/a** ou
**pendente parte N**. Evidência: spec (`spec/requests/seguranca_login_spec.rb` = `SL`, item `Lx`) ou
comando.

### Parte 1: login e sessão

| # | Superfície | O que testar | Como | Resultado | Evidência |
|---|---|---|---|---|---|
| 1.1 | Login web e API | E-mail inexistente, senha errada e conta desativada respondem igual (texto, status e tempo) | request spec | corrigido (L1: o web não pagava o bcrypt) | SL L1 |
| 1.2 | Esqueci a senha (web e API) | Mesma resposta para conta que existe e que não | request spec | ok | SL L1 |
| 1.3 | Login web | Força bruta: `rate_limit` 10/min por IP em entrar, Google, código e passkey | request spec | ok | SL L2 |
| 1.4 | Login API | Força bruta: Rack::Attack 5/min por IP no login, signup, Google, esqueci e redefinir | request spec | ok | SL L2 |
| 1.5 | Login web e API | Trava por conta (além do IP) contra tentativa distribuída | leitura do código | aceito (A1) | — |
| 1.6 | Cadastro web, API e Google | Com a instalação em uso, ninguém de fora cria outra instalação | request spec | corrigido (S1) | SL L3 |
| 1.7 | 2FA | Senha sem código não cria sessão nem token | request spec | ok | SL L4 |
| 1.8 | 2FA × Google | O Google também pede o código (web e API) | request spec | ok | SL L4 |
| 1.9 | 2FA × refresh, convite | Refresh não é login; convite com e-mail de conta existente não entra nela | request spec | ok | SL L4 |
| 1.10 | 2FA | Código pendente vence em 5 min; código TOTP usado não vale de novo | request spec | ok | SL L4, `onda_a2_spec` |
| 1.11 | 2FA | Tentativas do código limitadas por conta | leitura do código | pendente parte 4 | registro privado |
| 1.12 | 2FA × passkey | Passkey entra sem o código | leitura do código | aceito (A2) | — |
| 1.13 | Passkey | Desafio de uso único (web e API), assinatura, origem, RP e contador | request spec | ok | SL L5, `onda_a2_spec` |
| 1.14 | Passkey | Repetição da resposta fora do fluxo normal | leitura do código | pendente parte 4 | registro privado |
| 1.15 | Desativar pessoa | Derruba sessão web, `ma_remember`, tokens do app, refresh e chave de integração | request spec | ok | SL L6 |
| 1.16 | Reativar pessoa | Sessões web antigas não voltam | leitura do código | pendente parte 4 | registro privado |
| 1.17 | Trocar a senha (web e app) | Derruba os tokens do app (menos o do aparelho que trocou), a sessão de outro navegador e o `ma_remember` | request spec | corrigido (S2) | SL L7 |
| 1.18 | Redefinir pelo e-mail | Revoga os tokens; o link vale uma vez e 30 min | request spec | ok | SL L7 |
| 1.19 | Sair | A sessão de cookie deixa de valer no servidor | leitura do código | pendente parte 4 | registro privado |
| 1.20 | Convite `/convite/:token` | Uso único; vence em 7 dias; guarda só o digest | request spec | ok | SL L8 |
| 1.21 | Convite | Aceite simultâneo do mesmo link | leitura do código | pendente parte 2 | registro privado |
| 1.22 | Cookies | `ma_remember` HttpOnly + SameSite=Lax; Secure (e sessão Secure) quando o pedido é https; por http na LAN continua entrando | request spec | corrigido (S3) | SL L9 |
| 1.23 | Telas de Segurança | CSRF: ligar/desligar 2FA, códigos, passkey e Google exigem o token do formulário | request spec | ok | SL L10 |
| 1.24 | Sessão web | Fixação: a sessão é refeita ao entrar (`reset_session`) | leitura do código | ok | `ApplicationController#sign_in!` |
| 1.25 | Senha | Mínimo 8, máximo 72 (bcrypt), sem lista de senhas vazadas | leitura do código | aceito (A3) | — |
| 1.26 | Ponte do app (`/entrar/ponte`) | Token assinado, 2 min, uso único; destino do redirecionamento | leitura do código | pendente parte 4 | `AppScreen.redeem`, registro privado |
| 1.27 | Dependências | Gems e pacotes JS sem falha conhecida | bundler-audit, importmap audit | corrigido (D1) | seção Ferramentas |
| 1.28 | Código | Análise estática | brakeman | ok | seção Ferramentas |

### Partes 2 a 4

| # | Superfície | O que testar | Como | Resultado |
|---|---|---|---|---|
| 2.1 | Papéis por local (`SiteAuthorization`) | Sem papel = 404; ver qualquer; cadastro technician+; local e membros owner | request spec com o ambiente | pendente parte 2 |
| 2.2 | Risco do ponto | normal guest+, sensitive operator+, critical resident+ (web, API, cena, automação, Alexa, MCP) | request spec | pendente parte 2 |
| 2.3 | Papel vencido | `expires_at` vencido = sem acesso | request spec | pendente parte 2 |
| 2.4 | API `/api/v1` | BOLA (id de outro local/instalação), BFLA (membro em rota de dono), mass assignment, paginação | request spec | pendente parte 2 |
| 2.5 | `/cable` | Conexão só com sessão ou access token válido; assinatura de stream de local sem papel | spec de canal | pendente parte 2 |
| 2.6 | `ServiceApiKey` | Fora de `site_ids` = 404; ação fora de `key_actions`/`scopes` = 403; vencida/revogada = 401; `write` só em ponto virtual | request spec com as 3 chaves do ambiente | pendente parte 2 |
| 2.7 | Pessoas e convites | Admin não convida dono; membro não muda papel; desativar o dono | request spec | pendente parte 2 |
| 3.1 | OAuth Alexa | `redirect_uri` exato, código de uso único (5 min), segredo do cliente, troca por refresh | request spec | pendente parte 3 |
| 3.2 | `/alexa/smart_home` | Token só da Alexa, só o local do vínculo, só pontos expostos, risco | request spec | pendente parte 3 |
| 3.3 | Google Smart Home | Mesmo que 3.1 e 3.2 em `/google/smart_home` | request spec | pendente parte 3 |
| 3.4 | Webhooks de automação | Token por automação, sem enumeração, limites de corpo | request spec | pendente parte 3 |
| 3.5 | Webhooks de mensageiros | Assinatura ou segredo do provedor, repetição | request spec | pendente parte 3 |
| 3.6 | MCP | Token `ma_mcp_` por pessoa e local, papel × risco, revogação | request spec | pendente parte 3 |
| 3.7 | `GuestLink` | Validade, revogação, só o que o link mostra | request spec | pendente parte 3 |
| 3.8 | `Cameras::HlsToken` | Token por câmera e pessoa, validade, sem acesso a outra câmera | request spec | pendente parte 3 |
| 3.9 | Supervisor | `SUPERVISOR_TOKEN` obrigatório, só na rede interna; app de terceiro (manifesto) não ganha privilégio no Docker | leitura + spec | pendente parte 3 |
| 3.10 | "Chamar HTTP" (`SafeHttp`) | SSRF para a rede interna e metadados | request spec | pendente parte 3 |
| 4.1 | Túnel | Só o que precisa sai pelo túnel; IP real do cliente para os limites | teste local com proxy | pendente parte 4 |
| 4.2 | `RemoteAccess` | Ligar/desligar só dono; segredo do provedor fora do log | request spec | pendente parte 4 |
| 4.3 | Cabeçalhos | HSTS, CSP, X-Frame-Options, `force_ssl` atrás do túnel | curl local | pendente parte 4 |
| 4.4 | Reteste | Todos os itens das partes 1 a 3 de novo | spec + ferramentas | pendente parte 4 |

## Achados corrigidos ou aceitos

| Id | Superfície | Gravidade | Estado | O que era e o que mudou | Evidência |
|---|---|---|---|---|---|
| S1 | Cadastro (web, API, Google) | crítica | corrigido | Com a instalação em uso, qualquer pessoa que chegasse ao servidor criava outra instalação e virava dona dela. Agora, depois do primeiro dono, conta nova só por convite (`Signup`); `OPEN_SIGNUP=true` reabre (a demonstração da VPS) | SL L3 |
| S2 | Troca de senha | alta | corrigido | Trocar a senha não derrubava os tokens do app em outros aparelhos. Agora derruba (web: todos; app: menos o do aparelho que trocou). Vínculos de integração (Alexa, Google Home, MCP) e chaves de serviço seguem; redefinir pelo e-mail derruba todos os tokens | SL L7 |
| S3 | Cookies | média | corrigido | `ma_remember` e a sessão saíam sem Secure pelo túnel (o servidor da casa roda com `FORCE_SSL=false`). Agora Secure quando o pedido é https; por http na LAN, sem (senão o login quebra) | SL L9 |
| L1 | Login web | baixa | corrigido | E-mail inexistente respondia mais rápido que senha errada | SL L1 |
| D1 | Dependências | crítica (gems) | corrigido | Rails 8.1.4.1, rack 3.2.9, puma 8.1.4, websocket-driver 0.9.2, mqtt 0.7.0, msgpack 1.8.7, addressable 2.10.0 | `bundle-audit check` |
| A1 | Login | média | aceito | Sem trava por conta (só por IP): travar por e-mail deixaria qualquer um trancar o dono ou a conta do revisor da Play | — |
| A2 | 2FA × passkey | baixa | aceito | Passkey entra sem o código: ela já é posse + biometria/PIN (mesma decisão dos grandes provedores) | — |
| A3 | Senha | baixa | aceito | Sem consulta a lista de senhas vazadas: a instalação não depende de serviço de fora para entrar; mínimo 8 | — |
| A4 | Cadastro e convite | baixa | aceito | Convite e cadastro (demo) avisam quando o e-mail já existe: sem isso a pessoa não sabe por que não entra; o caminho tem limite por IP | — |

## Efeitos das correções da parte 1

- **App logado nos celulares:** nada cai na atualização. Só quem trocar a senha depois dela vê os
  outros aparelhos pedirem login de novo (é o motivo da correção).
- **Revisor da Play:** a conta da demonstração entra por e-mail e senha, que não mudou; a demonstração
  sobe com `OPEN_SIGNUP=true`, então criar conta lá continua como antes.
- **Servidor da casa por http na LAN:** cookies sem Secure, o login continua (spec SL L9).
- **Instalação de cliente:** a tela de entrar não mostra mais "Criar conta" depois do primeiro dono;
  gente nova entra pelo convite (Configurações → Pessoas).
