# Segredos da instalação (issues#146)

Configurações → **Segredos** (só o Dono, numa instalação só, como a Fila) lista todos os segredos da instalação,
com origem, dono, idade e situação. A mesma lista sai em `GET /api/v1/system/secrets` (sem valores). **Nenhum valor
aparece** na tela, na API, em log, trace, flash, AuditEvent, exportação ou no resumo do integrador: a tela mostra no
máximo os 4 últimos caracteres, e nada para segredos com menos de 12.

## Origens (`Secrets::SOURCES`)

| Origem | Onde mora | Como troca |
|---|---|---|
| Aparelho | `devices.credential` (cifrado) | Troca guiada para `tuya_local` (local_key), `xiaomi_miot` (token) e `go2rtc` (senha da câmera/DVR); os outros levam à página do aparelho |
| Integração | `integrations.credentials` (cifrado) | Reconfigurar (`connect_integration_path`: QR da Tuya, login da Alexa, OAuth). Não reconfigurável (Sistema, MQTT, importar do HA): sem ação |
| IA | `ai_accounts.api_key` (cifrado) | Troca guiada com o teste de Configurações → IA |
| Ação HTTP | `secret` cifrado da ação "Chamar HTTP" na DSL | Editor da automação |
| Webhook | `automations.webhook_token` | Editor da automação (gerar outro) |
| Servidor | `.env` da instalação (lista `config/secrets/server_env.list`) | "Trocar agora" nas marcadas `auto` (troca automática, abaixo); as outras à mão, pelo roteiro, e o Dono marca "Troquei" com a data |

Origem nova = classe em `app/services/secrets/sources.rb` + nome em `Secrets::SOURCES`. O inventário lê o segredo
de onde ele já está e não copia para outro lugar.

## Idade e situação

- **Idade**: `secret_rotated_at` (aparelho, integração, IA), gravado pelo `SecretRotation` sempre que o valor muda,
  venha de onde vier (troca guiada, Reconfigurar, varredura que atualiza a local_key, edição do aparelho); nulo =
  conta da criação. Ação HTTP e webhook contam do último salvamento da automação. Servidor: a data do "Troquei"
  ou da troca automática concluída (`tenants.settings["secrets"]["server"]`).
- **Prazo**: 365 dias por padrão, ajustável na tela (`tenants.settings["secrets"]["max_age_days"]`, 30 a 3650).
  **Vencendo** = faltam 30 dias ou menos.
- **Situações**: ok, vencendo, vencido, vazio (obrigatório sem valor), sem data (servidor sem "Troquei"), não usado
  (opcional ausente, aparelho desativado ou removido, conta de IA desligada) e padrão de fábrica (usuário/senha de
  DVR/câmera da lista `Secrets::FACTORY_DEFAULTS`, comparada em memória, sem log).
- **Saúde** (`Health::Checks::Secrets`, "Segredos"): vencido, vazio e sem data = aviso; padrão de fábrica = erro.
  Os do servidor sem data viram **um** aviso só, com a contagem. O resumo do integrador leva só a situação e a
  contagem da verificação, nunca nomes nem valores.
- **Central do integrador** (issues#161): o resumo leva o bloco `secrets` com as contagens, a idade do
  mais antigo e os vencidos/a vencer pelo `kind` (tipo fixo: `ai:anthropic`, `device:tuya_local`,
  `server:DB_PASSWORD`...), nunca o nome, o dono nem o valor; a central mostra e avisa o vencido
  (`docs/PROPOSTA-integrador.md`). Origem nova: dê um `kind:` fixo à `Entry` (sem ele, vale a origem).

## Troca guiada (3 passos)

1. O que trocar do lado do aparelho ou serviço (texto do driver: `secret_hint`; IA: do provedor).
2. O valor novo (`type=password`, `autocomplete=off`).
3. **Teste só de leitura** com o valor novo, ainda sem gravar, numa tentativa só (senha errada repetida bloqueia o
   DVR) e nunca um comando: conexão curta de estado no Tuya, `miIO.info` no Xiaomi, GET autenticado no `info` (ou no
   `snapshot`) do perfil do DVR (`config/device_maps/dvr.yml`) e a pergunta curta da IA. Falhou: o valor antigo fica
   e a tela mostra o erro saneado (`Secrets.sanitize` troca o valor por `[filtrado]`). Passou: grava e deixa o
   AuditEvent `secret.rotated` (quem e qual segredo, sem valor).

Driver novo com troca guiada = `secret_test(device, value)` (levanta erro se falhar), `secret_hint` e, se precisar,
`secret_testable?(device)` e `secret_required?(device)` como métodos de classe.

## Diagnóstico: `bin/ma-env`

Nunca `env`, `printenv` ou `docker inspect` mostrando valores. Use:

```bash
cd /opt/minha-automacao
sudo ./ma-env                 # o .env ao lado (o install.sh copia o ma-env e o ma-env.list para a pasta)
sudo ./ma-env --container     # o ambiente do container web (docker compose exec -T web env, mascarado)
```

Mostra nome, se está definida e o tamanho; valor em claro só para as variáveis `public` da lista; URL com
usuário:senha sai com `***` no lugar da senha; obrigatória ausente aparece como `FALTANDO`.

## Troca automática (issues#160)

Configurações → Segredos → Servidor mostra **Trocar agora** nas variáveis marcadas `auto` em
`config/secrets/server_env.list`: `DB_PASSWORD`, `MQTT_PASSWORD`, `SUPERVISOR_TOKEN`, `Z2M_FRONTEND_TOKEN` e as chaves
de serviço (`service_key`: `HOMEKIT_BRIDGE_KEY`, `MATTER_BRIDGE_KEY`, `BLE_SCANNER_KEY`, `DHCP_WATCH_KEY`,
`TUYA_UDP_WATCH_KEY`). Só o Dono, só com supervisor (na VPS de demonstração o botão não aparece), só variável
definida no `.env` e, na chave de serviço, só se ela for uma chave de integração ativa desta instalação. A API é
`POST /api/v1/system/secrets/:name/rotate` (202 com o andamento; 403 fora do Dono e para chave de integração, 422
nome sem troca automática, 503 sem supervisor, 409 já há atualização, restauração ou troca em andamento) e o
`GET /api/v1/system/secrets` traz a última troca em `meta.rotation`. Uma variável por vez.

**Fluxo.** O Rails pede ao supervisor `POST /system/secrets/rotate {names: [NOME], id, user_id}` (com o
`SUPERVISOR_TOKEN`), que roda o `bin/ma-rotate` num container à parte (`minha-automacao-rotate-<ts>`, o mesmo rótulo
do atualizador: um por vez). O script:

1. **backup**: copia o `.env` para `backups/env-antes-da-troca-<ts>` (chmod 600); na `DB_PASSWORD`, também o
   `pg_dump` em `backups/antes-da-troca-<ts>.sql.gz` (guardado 30 dias).
2. **apply**: gera o valor (64 caracteres hexadecimais) ali mesmo. Na `DB_PASSWORD`, primeiro o `ALTER USER
   minha_automacao` pelo `docker compose exec -T db psql`, com o comando no stdin (o `POSTGRES_PASSWORD` do compose
   só vale na criação do volume). Depois regrava **só a linha** da variável no `.env`, mantendo as outras e o
   chmod 600.
3. **restart**: `docker compose up -d` com os perfis dos serviços que estavam rodando (homekit, matter-bridge,
   bluetooth, dhcp, tunnel...) e espera o `/up` do web por até 5 minutos (60 × 5 s); na `DB_PASSWORD` também uma
   conexão de verdade com o banco.
4. **apps** (só `MQTT_PASSWORD` e `Z2M_FRONTEND_TOKEN`, as de `AppCatalog::SERVER_ENV`): o supervisor novo, que já
   leu o valor novo, recria os apps instalados que recebem a variável (`recreate-apps`). App que falhar aparece no
   status (`apps_failed`), mas não desfaz a troca: recrie em Configurações → Aplicativos.

**Chave de serviço.** O valor é uma `ServiceApiKey`: o Rails cria a nova com o mesmo nome, locais, permissões e
validade da antiga e manda o token direto ao supervisor (campo `value`, que só vai no Env do container do script;
nunca em argumento, tela, log, flash ou params logados). Concluída, a antiga é revogada; voltou ou falhou, a nova é
revogada e a antiga continua.

**Status** em `backups/secrets-status.json` (o web lê em `/backups`): `id` da operação, `name`, `user_id`, `state`
(`running`, `done`, `rolled_back`, `failed`), `step` (`backup`, `apply`, `restart`, `apps`, `rollback`, `done`),
`at`, `message` e `apps_failed`. Nunca o valor. A tela se atualiza sozinha enquanto roda e mostra o resultado depois.

**Depois do reinício** o `SecretRotationSyncJob` (a cada minuto) aplica o resultado de cada operação uma vez só
(`tenants.settings["secrets"]["operations"]`, pelo id): `done` grava a data no mesmo lugar do "Troquei", cria o
AuditEvent `secret.rotated` (quem pediu, `env-<NOME>`, sem valor) e revoga a chave antiga; `rolled_back`/`failed`
não gravam data (o aviso da Saúde continua) e revogam a chave nova. Pedido que o script nunca começou vira falha
em 30 minutos.

**Volta.** Se a instalação não responder: na `DB_PASSWORD`, `ALTER USER` de volta para o valor antigo; restaura o
`.env` da cópia, sobe de novo e espera o `/up`. Voltou: `rolled_back` e a cópia é apagada.

**Se terminar em `failed`.** Com `step` `backup` ou `apply`, nada foi trocado. Com `step` `rollback`, nem a volta
subiu: o `.env` já é o anterior e a cópia ficou em `backups/env-antes-da-troca-<ts>`. No servidor:

```bash
cd /opt/minha-automacao
sudo docker compose ps                                # quem não subiu
sudo cmp -s .env backups/env-antes-da-troca-<ts> || sudo sh -c 'cat backups/env-antes-da-troca-<ts> > .env'
sudo docker compose up -d
```

Na `DB_PASSWORD`, se o web não conecta no banco, ponha no banco a senha que está no `.env` (sem imprimir):
`v=$(sudo sed -n 's/^DB_PASSWORD=//p' .env)` e
`printf "ALTER USER minha_automacao PASSWORD '%s';\n" "$v" | sudo docker compose exec -T db psql -U minha_automacao -d minha_automacao; unset v`,
depois `sudo docker compose up -d`. Em último caso, restaure o `backups/antes-da-troca-<ts>.sql.gz`
(`docs/backup.md`). Quando voltar ao ar, apague a cópia do `.env` e troque de novo pela tela.

## Roteiro por variável do servidor

Antes de qualquer troca: backup (Configurações → Backups). Gere o valor sem imprimir e grave direto no `.env`:

```bash
cd /opt/minha-automacao
novo=$(openssl rand -hex 24)                         # nunca dê echo no valor
sudo sed -i "s|^NOME=.*|NOME=$novo|" .env && unset novo
sudo docker compose up -d
sudo ./ma-env | grep '^NOME '                        # confere: "definida (48 caracteres)"
```

Depois, marque "Troquei" em Configurações → Segredos. As variáveis com troca automática (abaixo) não precisam
deste roteiro: use "Trocar agora". Ele continua valendo para elas só quando não há supervisor ou numa troca que
terminou em `failed`.

### DB_PASSWORD (e DATABASE_URL)
A senha também mora no banco: troque nos dois na mesma janela. Com o valor novo em `$novo` (sem imprimir):
`sudo docker compose exec -T db psql -U minha_automacao -d minha_automacao -c "ALTER USER minha_automacao PASSWORD '$novo'"`,
grave `DB_PASSWORD` no `.env` e `docker compose up -d` (o `DATABASE_URL` é montado pelo compose a partir dela).

### MQTT_PASSWORD (e MQTT_URL)
O usuário `automacao` do Mosquitto: grave no `.env` e `docker compose up -d` (o compose recria a senha do broker e
monta o `MQTT_URL`). Pontes de fora (zigbee2mqtt em outro aparelho) precisam da senha nova.

### SUPERVISOR_TOKEN, Z2M_FRONTEND_TOKEN
Só entre containers da própria instalação: gere, grave e `docker compose up -d` (ou "Trocar agora").

### HOMEKIT_BRIDGE_KEY, MATTER_BRIDGE_KEY, BLE_SCANNER_KEY, DHCP_WATCH_KEY, TUYA_UDP_WATCH_KEY
São chaves de integração (`ServiceApiKey`): gere outra em Configurações → Chaves (escopo do serviço), grave no
`.env`, `docker compose up -d` e revogue a antiga na mesma tela.

### CF_TUNNEL_TOKEN
Gere outro token no painel da Cloudflare (Zero Trust → Túneis → o túnel → "Refresh token"), grave e
`docker compose --profile tunnel up -d`.

### INTEGRATOR_TOKEN
Peça um token novo ao integrador (central `/integrador` → a instalação), grave e `docker compose up -d`.

### VAPID_PRIVATE_KEY
Trocar invalida todas as inscrições de Web Push (cada navegador precisa ativar de novo). Gere o par com
`bin/vapid-keys` dentro do container web, grave `VAPID_PUBLIC_KEY` e `VAPID_PRIVATE_KEY` juntos.

### GOOGLE_CLIENT_SECRET, FCM_CREDENTIALS_JSON
Gere no Google Cloud (credencial OAuth / conta de serviço do Firebase), grave e `docker compose up -d`; apague a
antiga lá.

### SECRET_KEY_BASE e AR_ENCRYPTION_* — não trocar à mão
Sem prazo. Trocar `SECRET_KEY_BASE` derruba todas as sessões e links assinados; trocar as `AR_ENCRYPTION_*` deixa
**ilegível tudo o que está cifrado** no banco (senhas de aparelho, contas, chaves de IA). A troca com recifragem fica
para a parte 3. Se uma delas vazou, fale com o integrador.
