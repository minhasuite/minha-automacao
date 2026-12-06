# Acesso remoto gerenciado

Como a casa é vista de fora (app no 4G, avisos com link, Alexa). Nenhuma
porta do roteador fica aberta: o servidor da casa abre um túnel de saída.

## O que existe (base)

- **Registro de provedores** `RemoteAccess::PROVIDERS` (`app/services/remote_access.rb`).
  Provedor = subclasse de `RemoteAccess::Provider` com `describe key:, icon:`,
  `fields` (`[{key, secret}]`, rótulos em `remote.<key>.fields.*` nos três
  idiomas), `enable!(tenant, form)` e `disable!(tenant)`. A tela
  (Configurações → Acesso remoto) desenha um cartão por provedor, sem `case`.
- **Cloudflare Tunnel** (`cloudflare`): a pessoa cria o túnel na Cloudflare
  (Zero Trust → Networks → Tunnels), aponta o hostname para `http://web:3000` e
  cola o token. O token fica cifrado em `tenants.settings["remote_access"]["secret"]`
  (Active Record Encryption) e nunca volta para a tela.
- **Quem roda o túnel** é o supervisor: `POST /system/remote {provider, token}`
  cria o container `minha-automacao-remote` (`cloudflare/cloudflared`, rede
  `<projeto>_default`, reinício automático); `DELETE /system/remote` remove;
  `GET /system/remote` diz o estado.
- **Túnel manual tem prioridade**: se o compose já roda o serviço
  `cloudflared` (perfil `tunnel`, `CF_TUNNEL_TOKEN` no `.env`, como no
  servidor de casa de hoje), a tela mostra "Configurado no servidor" e não
  liga outro. Nada aqui mexe nesse túnel.

## Pela central do integrador (issues#143, opção (a) do desenho)

O integrador cria o acesso de cada cliente na central (`/integrador/<id>` → "Criar acesso remoto") e a
instalação liga sozinha, sem conta do cliente na Cloudflare. O túnel é da **conta Cloudflare da MinhaSuite**
(gratuito).

### Fluxo

1. **Central** (`INTEGRATOR_HUB=1`, só o dono, `Integrator::Tunnel` + `CloudflareApi`): cria o túnel
   remotamente gerenciado (`config_src: cloudflare`), grava a entrada `ma-<nome>.<zona> → http://web:3000` com o
   `http_status:404` no fim, cria o CNAME proxied para `<tunnel_id>.cfargotunnel.com` e busca o token. Erro no
   meio desfaz o que já criou (sem túnel nem DNS órfão) e vira aviso na tela. Guarda em `installations`
   (`tunnel_id`, `tunnel_hostname`, `tunnel_dns_record_id`, `tunnel_token` cifrado, `tunnel_state`,
   `tunnel_error`, `tunnel_checked_at`). "Trocar token" gira o segredo do túnel; "Remover acesso" (e apagar a
   instalação) apaga o DNS **pelo id gravado** e o túnel. Ações viram `AuditEvent` sem o token.
2. **Resumo**: `POST /api/v1/integrador/resumo` responde, além de `max_version` e `status`, a chave
   `"tunnel": {"url", "token"}` ou `"tunnel": null`. O token só sai aqui (https), nunca em tela, flash, log
   ou auditoria. Chave **ausente** (central antiga) = a instalação não mexe; **null** = desliga o túnel da central.
3. **Instalação**: `Integrator.send_report!` entrega a resposta ao provedor `RemoteAccess::IntegratorTunnel`
   (`central`, sem campos, fora dos cartões editáveis), que liga pelo supervisor
   (`POST /system/remote {provider: "cloudflare", token}`, o mesmo `cloudflared`). Estado em
   `tenants.settings["remote_access"]` (`provider: "central"`, `url`, `secret` cifrado, e `central` = situação
   e erro para a tela), no tenant **mais antigo** do servidor (`RemoteAccess.central_tenant`, por `created_at`:
   o túnel é por servidor e, na prática, há uma empresa por servidor). Nunca em `storage/integrator.json`.
   Só reaplica quando o token muda ou o supervisor diz que o container não está rodando (o POST recria o
   container; reaplicar a cada 5 min derrubaria o acesso). Supervisor fora do ar não quebra o resumo.
4. O resumo seguinte leva o bloco `remote` só com a situação (`off`, `starting`, `running`, `manual`, `other`,
   `offline`) e a `url` do túnel da central: nada de token, IP ou nome (LGPD). A central grava em `tunnel_state`
   e mostra na página e no selo da lista; a situação ao vivo vem das conexões do túnel na API da Cloudflare
   (com a API fora, "último informado pela instalação").

### Prioridade

Túnel manual do compose (`CF_TUNNEL_TOKEN`, o supervisor responde 409) > provedor `cloudflare` ligado pelo dono
com token colado > túnel da central. Nos dois primeiros, a instalação não chama o supervisor e conta `manual` ou
`other`. Com o da central ligado, a tela da instalação esconde o "Desligar" (quem remove é a central) e o cartão
do token colado continua, com a nota de que ligar por ele substitui o da central.

### Subdomínio

`ma-<nome>.<CF_ZONE_NAME>`, um nível só (cabe no certificado universal gratuito; dois níveis pediriam o
Advanced Certificate, pago). `<nome>` escolhido pelo integrador (pré-preenchido com o nome da instalação):
`[a-z0-9]` e hífen, 3 a 30, sem hífen no começo, no fim ou duplo. Recusa: `Integrator::Tunnel::RESERVED`
(subdomínios da suíte e palavras como www, api, admin, central, demo, casa, mail), nome de outra instalação
(índice único em `tunnel_hostname`) e **qualquer registro que já exista** com esse nome na zona (consulta antes
de criar). A central nunca sobrescreve nem apaga registro por nome.

### Ambiente da central e o token da Cloudflare

`CF_API_TOKEN`, `CF_ACCOUNT_ID`, `CF_ZONE_ID` e `CF_ZONE_NAME` (`minhasuite.com`), no
`docker-compose.central.yml` a partir de `MINHA_AUTOMACAO_CENTRAL_CF_*` (vazias por padrão: sem as quatro, o
botão some e a página diz por quê). Criar o token é operação manual depois do deploy: Cloudflare → My Profile →
API Tokens → Create Custom Token com **só** estas permissões:

- **Account › Cloudflare Tunnel: Edit** (na conta da MinhaSuite);
- **Zone › DNS: Edit**, com Zone Resources = *Include › Specific zone › minhasuite.com*.

Grave os quatro valores em `vault/prod-env/minha-automacao-central.env` (minha-infra) e suba a central de novo.
Token com permissão a mais daria controle do DNS da zona inteira.

## IP real do cliente (`TRUSTED_PROXIES`)

Os limites por IP (`rate_limit` da web e Rack::Attack da API) contam o IP de quem está do outro lado,
não o do túnel. Quem pode dizer esse IP pelo `X-Forwarded-For` é só um proxy da lista `TRUSTED_PROXIES`
(CIDRs separados por vírgula). Padrão: `127.0.0.0/8,::1,172.16.0.0/12`, a rede do Docker, por onde chegam
o túnel SSH reverso (pela porta publicada), o `cloudflared` (perfil `tunnel` ou o do supervisor) e o Caddy
da VPS (demonstração e central).

- Pedido de um IP fora da lista (a LAN da casa, 10/8 e 192.168/16) tem os cabeçalhos de proxy apagados
  antes de tudo (`TrustedProxyHeaders`): o IP é o da conexão, e mandar `X-Forwarded-For` não troca nada.
- Pedido de um proxy da lista: vale o último IP do cabeçalho que não é proxy.
- Proxy novo na frente do MA (outra rede do Docker com outra faixa, um balanceador) entra na variável; sem
  isso, todos os pedidos saem com o IP do proxy e travam juntos no limite. O Docker usa 172.17–172.31 e,
  quando essas faixas acabam, passa a criar redes em 192.168/16: na instalação, confira a faixa da rede do
  compose (`docker network inspect <projeto>_default`) e, se não for 172.x, ponha-a em `TRUSTED_PROXIES`.

## Serviço gerenciado MinhaSuite (desenho, não implementado)

Objetivo: o cliente liga um botão e ganha `nome.minhasuite.com`, sem conta na
Cloudflare.

### Peças

1. **Central (`relay.minhasuite.com`)**, um serviço novo da suíte:
   - cadastro da instalação: o servidor da casa se registra com a conta do
     cliente na MinhaSuite e recebe um **id de instalação** e
     um **segredo de túnel** (rotacionável);
   - escolha do subdomínio (`[a-z0-9-]{3,30}`, único, palavras reservadas
     bloqueadas), um por instalação, com troca limitada (1 por 30 dias);
   - DNS curinga `*.minhasuite.com` apontando para os relays;
   - **relays** (2+ regiões): terminam o TLS (certificado curinga), acham o
     túnel ativo do subdomínio e repassam HTTP/WebSocket (o `/cable`) por ele.
2. **Cliente na casa**: provedor `MinhaSuiteRelay` neste registro. Duas opções
   de transporte, escolher na implementação:
   - (a) **feita pela central do integrador** (seção acima): a central cria e
     gerencia um túnel Cloudflare por cliente pela API da Cloudflare (conta da
     MinhaSuite) e entrega o token pelo resumo; falta só o autosserviço (o
     cliente escolher o subdomínio sem o integrador);
   - (b) túnel próprio (WebSocket/HTTP2 de saída, ex. `frp` ou `rathole`)
     num container do supervisor, com o segredo de túnel.
   A opção (a) é a mais rápida de lançar; a (b) tira a dependência de terceiro.
3. **Tela**: o cartão "Acesso MinhaSuite" (já desenhado como "Em breve") vira
   o formulário do provedor: escolher o subdomínio, ver o estado e o tráfego do mês.

### Cobrança

O MA é aberto e grátis (sem planos). Se o relay gerenciado virar serviço pago,
a cobrança fica na central do relay, não no MA.

### Segurança

- O relay nunca vê senha nem sessão em claro fora do TLS dele; logs só com
  subdomínio, status e bytes.
- Rate limit por subdomínio no relay; bloqueio manual pela central.
- O servidor da casa continua exigindo login; o relay não autentica por ele.
