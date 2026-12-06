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
   - (a) a central cria e gerencia um túnel Cloudflare por cliente pela API da
     Cloudflare (conta da MinhaSuite) e devolve o token: o cliente continua
     sendo o `cloudflared` do supervisor, sem código novo de túnel;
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
