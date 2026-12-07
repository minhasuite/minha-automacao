# Instalação, atualização e imagem pronta

## Instalar (um comando)

Numa máquina com **Debian 12+, Ubuntu 22.04+ ou Raspberry Pi OS 64 bits**, com SSD
e acesso à internet. O que comprar está em [hardware.md](hardware.md): mini PC
x86_64 de 4 núcleos sem ventoinha com **8 GB** (16 GB recomendado), SSD de 128 GB
ou mais e rede cabeada. **4 GB não bastam** com câmeras abertas, aplicativo
"Pesado" do catálogo ou voz local: servem só para casa pequena (até ~150 pontos)
sem nada disso, como um Raspberry Pi 5 com SSD. Nada de eMMC pequena nem
notebook; cartão SD só no Raspberry Pi e sem recomendação (seção "Imagem pronta
para Raspberry Pi 4 e Pi 5").

```bash
curl -fsSL https://raw.githubusercontent.com/minhasuite/minha-automacao/master/install.sh | sudo bash
```

O `install.sh` (na raiz do repo, versionado):

1. confere o sistema e o processador (64 bits);
2. instala o Docker pelo `get.docker.com` se faltar (com o plugin Compose);
3. baixa a imagem (`MA_TAG`, padrão `latest-stable` = última versão numerada),
   cria `/opt/minha-automacao` e tira o `docker-compose.local.yml` de dentro da
   imagem como `docker-compose.yml` (o mesmo que a atualização faz; não depende
   do repositório);
4. gera os segredos **na própria máquina** (`.env`, `chmod 600`): `SECRET_KEY_BASE`,
   senhas do banco e do MQTT, chaves do Active Record Encryption, `SUPERVISOR_TOKEN`,
   par VAPID do Web Push; grava `APP_HOST` (IP da máquina), `WEB_PORT` e `IMAGE`;
   copia o `ma-env` e a lista `ma-env.list` para a pasta (diagnóstico mascarado, abaixo);
5. escolhe o **perfil** (`leve` ou `padrao`, abaixo) e grava `MA_PERFIL` e, no leve,
   os valores enxutos no `.env`;
6. baixa as imagens, sobe o compose e espera o `/up`;
7. com `MA_CODIGO`, liga a casa à central do integrador (`bin/rails integrador:registrar`
   dentro do container `web`, código pelo ambiente, nunca na linha de comando) e mostra
   "Registrada na central como <nome>" ou o erro; falha aqui não falha a instalação;
8. mostra o endereço: abrir no navegador leva à **primeira configuração**
   (conta do dono → central do integrador, opcional → casa → descoberta → áreas →
   painel → família e app), o perfil usado e como trocar.

Rodar de novo é seguro (não troca segredo nem apaga dado). Variáveis opcionais:
`MA_DIR`, `MA_TAG` (sem ela, rodando de novo, fica o `IMAGE=` do `.env`; na primeira vez, `latest-stable`; ex.: `v0.9.0`), `MA_PORT` (padrão 80),
`MA_IMAGE` (repositório da imagem), `MA_PERFIL` (`leve` ou `padrao`; seção seguinte), `MA_CODIGO`, `MA_CENTRAL` (abaixo),
`MA_INTEGRATOR_URL` e `MA_INTEGRATOR_TOKEN` (central do integrador; seção "Cliente do integrador").
A variável vai depois do `sudo` (`... | sudo MA_PERFIL=leve bash`). Imagem já carregada na máquina (`docker load`,
sem internet, como no primeiro boot da imagem pronta) também serve: o instalador, o
supervisor e o `bin/ma-update` usam a local quando o registro não responde.

**Central do integrador por código (issues#142)**: em vez de copiar
`INTEGRATOR_URL`/`INTEGRATOR_TOKEN` para o `.env` do cliente (e reiniciar web e
worker), o integrador cria a instalação na central ("Nova instalação" mostra um
código como `ABCD-2345`, de uso único, válido por 7 dias) e o código entra por um
destes caminhos:

- no instalador: `curl -fsSL .../install.sh | sudo MA_CODIGO=ABCD-2345 bash`
  (`MA_CENTRAL` = outra central; padrão `https://central-automacao.minhasuite.com`).
  Rodar de novo com a casa já ligada não registra outra vez;
- na primeira configuração, passo "Central do integrador" (opcional);
- depois, em Configurações → Sistema → Central do integrador (só o dono; "Desligar"
  apaga a ligação).

A instalação troca o código por um token novo em `POST /api/v1/integrador/registro`
e guarda URL, nome e token (cifrado) em `storage/integrator.json`; o próximo resumo
já sai, sem reiniciar nada. Servidor reinstalado: "Gerar novo código" na página da
instalação na central (o token antigo para de valer quando o código é usado). O
`.env` continua valendo como alternativa manual e, se presente, manda.

**Acesso ao GHCR (o 403 do `sha-*`)**: o pacote `ghcr.io/minhasuite/minha-automacao`
herda a visibilidade do repositório, que é **privado**; pull anônimo responde
`unauthorized`/403 (conferido em 2026-11-02, inclusive no `sha-<sha>` de um deploy
antigo). Para vender, o dono da organização precisa deixar o **pacote público**
(GitHub → organização → Packages → minha-automacao → Package settings → Change
visibility → Public; não há API para isso). O código continua privado; só a
imagem fica legível. Enquanto isso, a máquina precisa de `docker login ghcr.io`
com um token `read:packages` antes do `install.sh` (não recomendado para cliente:
o token fica na máquina), e o supervisor não manda credencial no pull (a
atualização pela tela só funciona com pacote público ou imagem já carregada).
O `install.sh` em si e as releases também estão no repo privado: publicar o
script num endereço público (ex.: `https://get.minhasuite.com/automacao`) e pôr
`UPDATE_TOKEN` (leitura de releases) no `.env` até o repo/espelho de releases
ser público. O `bin/deploy-local` continua sendo o caminho do desenvolvedor
(imagem enviada pelo SSH, sem GHCR).

**Testado em máquina limpa** (2026-11-02, containers com systemd e Docker dentro,
no lugar de VMs): Debian 13 e Ubuntu 24.04 — Docker instalado pelo script,
`/up` 200, raiz → `/primeira-configuracao` ("Crie a conta do dono"); atualização
pela rota do supervisor de uma versão para a seguinte (`done`) e para uma versão
que não sobe (`rolled_back`, `/up` 200 na anterior).

### Cliente do integrador (`MA_INTEGRATOR_URL`, `MA_INTEGRATOR_TOKEN`)

Na central (`/integrador`), crie a instalação e copie o token (aparece uma vez). Na máquina do cliente:

```bash
curl -fsSL https://raw.githubusercontent.com/minhasuite/minha-automacao/master/install.sh \
  | sudo MA_INTEGRATOR_URL=https://central-automacao.minhasuite.com MA_INTEGRATOR_TOKEN=ma_inst_... bash
```

O instalador grava `INTEGRATOR_URL` e `INTEGRATOR_TOKEN` no `.env` só se a chave ainda não existir (não
sobrescreve; para trocar, edite o `.env`), e o `web` recebe pelo `env_file`. A instalação passa a mandar o resumo a
cada 5 min e, quando a central cria o acesso remoto (`ma-<nome>.minhasuite.com`, `docs/remote-access.md`), recebe
o túnel na resposta e o supervisor liga sozinho, sem passo manual. Valor fora do formato (endereço sem `http(s)://`,
token com espaço) para o instalador antes de mexer em qualquer coisa do `.env`.

### Perfil: leve ou padrão (`MA_PERFIL`)

O `padrao` é pensado para 4 núcleos e 6 GB com aplicativos ao lado (2 processos
Puma, 6 threads no worker). O `leve` é para máquina pequena **ou quente**: 1 Puma,
3 threads no worker, 1 tarefa lenta por vez, Postgres com menos memória e a
pré-carga de câmera desligada (`CAMERA_PRELOAD=off`). Os ouvintes de aparelho
(Tuya, MQTT, ONVIF, DVR), a leitura periódica e a gravação contínua continuam
ligados nos dois; os serviços opcionais do compose (voz, Matter, Thread, HomeKit,
Bluetooth, DHCP, gravador de firmware) continuam desligados nos dois. Os valores
de cada perfil e o motivo estão em `docs/desempenho.md` ("Perfis").

**Escolha** (sem pergunta: o script roda por `curl | sudo bash`, sem teclado):

1. `MA_PERFIL` na chamada manda sempre (valor fora de `leve`/`padrao` = erro e nada muda);
2. senão, o `MA_PERFIL` que já está no `.env` continua;
3. senão, se o `.env` já existia (instalação anterior ao perfil), fica `padrao`:
   rodar o instalador de novo não troca sozinho o perfil de quem já está instalado;
4. senão (instalação nova), pela memória: `MemTotal` do `/proc/meminfo` até
   **4608 MiB** = `leve` (cobre a máquina de 4 GB, que mostra ~3,8 GB), acima = `padrao`.

**Máquina que esquenta deve usar o leve mesmo com memória sobrando** (o HP da
casa, que desliga perto de 114 °C, é o caso). A Saúde → Servidor mostra
"Perfil: leve" ou "Perfil: padrão" e, com a temperatura em atenção no padrão,
sugere o leve.

**Trocar depois**: rodar o instalador de novo com a variável. Não mexe em
segredo, em `IMAGE=` nem em dado; só reescreve as chaves do perfil e sobe de novo.

```bash
curl -fsSL https://raw.githubusercontent.com/minhasuite/minha-automacao/master/install.sh | sudo MA_PERFIL=leve bash
```

**Valor à mão**: o instalador só escreve ou remove uma chave do perfil
(`WEB_CONCURRENCY`, `RAILS_MAX_THREADS`, `DB_POOL_WEB`, `JOB_THREADS`,
`JOB_SLOW_THREADS`, `DB_POOL`, `PG_SHARED_BUFFERS`, `PG_MAX_CONNECTIONS`,
`PG_WORK_MEM`, `CAMERA_PRELOAD`) se ela falta ou tem exatamente o valor de um dos
dois perfis. Outro valor é seu: fica, e a saída avisa ("Aviso: JOB_THREADS=4 ficou
como está"). O padrão não grava nenhuma chave (o compose usa os padrões dele);
trocar de leve para padrão remove as que estão no valor do leve. Em instalação
anterior ao perfil, o padrão não remove nada (um `CAMERA_PRELOAD=off` escrito à
mão fica). A lógica fica no próprio `install.sh` (`perfil_escolher`,
`perfil_aplicar`) e é testada em `spec/services/perfil_leve_spec.rb`.

**Atualização**: o `bin/ma-update` (tela ou linha de comando) só troca `IMAGE=`
no `.env`, então o perfil e os valores ficam; o compose novo vem da imagem e lê as
mesmas variáveis com os mesmos padrões (o spec confere). Compose antigo com o
`.env` do leve sobe do mesmo jeito: variável que ele não usa sobra sem efeito.

### Depois da instalação: Alexa, Google Home e Apple Casa (ponte Matter)

O `install.sh` não liga a ponte Matter: ao fim dele ainda não existe o Dono
(criado na primeira configuração), e é ele quem libera a chave. Depois da
primeira configuração, o Dono abre **Local → Matter**, marca o que expor e
toca em **Ligar a ponte**. O supervisor sobe `minha-automacao-matter-bridge`
(imagem `ghcr.io/minhasuite/minha-automacao-matter-bridge` da versão em uso),
com a chave do serviço emitida sozinha e um passcode próprio da instalação
(sorteado uma vez, guardado no volume). O QR e o código aparecem na mesma aba,
com o roteiro para a Echo, o Google Home e o Apple Casa. Detalhes e limites em
`docs/integracoes.md` ("Ponte Matter (expor)").

## Atualizar (um clique)

Configurações → Sistema → **Atualização** mostra a versão instalada (a tag da
imagem em `IMAGE` e o commit em `APP_VERSION`) e a mais nova publicada.

- **Fonte das versões** (`Updates::SOURCES`, registro): hoje as releases do
  GitHub (`UPDATE_REPO`, padrão `minhasuite/minha-automacao`; `UPDATE_TOKEN`
  se o repo for privado). A tag da release é a tag da imagem no GHCR. Fonte
  nova (GHCR direto, servidor próprio) = módulo com `key` e `latest` + nome em
  `SOURCES`.
- **Canais (distribuição, `docs/PROPOSTA-distribuicao.md`)**: todo master
  verde vira uma **beta** `vX.Y.Z-beta.N` (pré-release + imagem
  `:vX.Y.Z-beta.N` e `:latest-beta`); toda segunda às 10h o
  `promover-estavel.yml` promove a **estável** `vX.Y.Z` (mesmo commit; o
  CI/CD da tag publica a imagem e a release) só a partir da beta que a central
  do integrador diz estar apta: N dias (padrão 3) sem falha em todos os pilotos
  que a rodaram. Central fora do ar ou nenhuma apta = nada é promovido; à mão,
  o input `forcar` passa por cima e fica escrito na tag. Em
  Configurações → Sistema o dono escolhe o canal (Estável/Beta, em
  `storage/update-settings.json`, por servidor); ligado a uma central do
  integrador (`INTEGRATOR_URL`/`INTEGRATOR_TOKEN`), o canal vem dela pelo grupo
  da instalação (Piloto = Beta, Cliente = Estável) e aparece travado, "definido
  pelo integrador". Liga também **Atualizar sozinho**:
  o `UpdateAutoJob` (a cada 15 min) atualiza na janela de 2 h escolhida,
  estável só com 2 dias de publicada, e não repete sozinho a versão que voltou
  ou falhou. O fim de toda atualização vira aviso para dono e administradores.
  **Versão ainda sem imagem para o processador** (issues#164): a release sai no
  job `build`, e o arm64 (Raspberry Pi) chega depois, pelo `imagem-arm64.yml`.
  Se o supervisor ou o `bin/ma-update` veem que a versão nova não tem imagem
  para a arquitetura da máquina, nada é trocado, a versão **não** vira
  `failed_tag`, não há aviso de falha e o Atualizar sozinho tenta de novo na
  próxima janela; o botão mostra "Ainda não disponível para este processador"
  por até 2 h (`Updates::ARCH_RETRY`). Em amd64 nada muda.
  Quem roda `X.Y.Z-beta.N` não "atualiza" para a `X.Y.Z` (beta anterior
  promovida): espera a próxima estável.
- **Publicar uma versão à mão** (mudança grande, `vX.Y.0`): `git tag -a v1.2.0 -m "Resumo da versão" && git push
  origin v1.2.0`. O CI (`ci-cd.yml`) roda a qualidade, constrói a imagem com a
  versão gravada (`RELEASE_TAG`), publica `:v1.2.0` e `:latest-stable` e só
  então cria a release `v1.2.0` (notas = mensagem da tag + commits desde a tag
  anterior). Sem deploy na VPS (o master continua publicando `:latest`/`:sha-*`
  e fazendo o deploy da demonstração). Só tags `vX.Y.Z` disparam.
- A versão instalada mostrada é a `RELEASE_TAG` da imagem (ou a tag de `IMAGE`
  em imagens do master): quem instalou `latest-stable` não vê "atualização
  disponível" da própria versão.
- **Atualizar agora** (só o dono) → `POST /system/update` no supervisor, que
  baixa a imagem e cria um container à parte (`docker:27.5-cli`, com o socket do
  Docker e a pasta do compose no mesmo caminho) rodando o `bin/ma-update`:
  1. backup do banco (`backups/antes-da-atualizacao-<data>.sql.gz`);
  2. baixa a imagem nova e pega o `docker-compose.local.yml` de dentro dela
     (o atual fica em `backups/docker-compose-<data>.yml`);
  3. troca `IMAGE=` no `.env` e sobe o compose;
  4. espera o `/up` por até 5 minutos; se não responder, volta o compose e a
     imagem anteriores; se nem assim subir (migração já aplicada), restaura o
     backup do banco e sobe a anterior.
  O andamento fica em `backups/update-status.json` (`state`: running, done,
  rolled_back, failed; `step`: backup, pull, restart, rollback); a tela lê em
  `/backups` e recarrega sozinha enquanto roda.
- Por que um container à parte: o `docker compose up` recria o próprio
  supervisor; o atualizador não pode morrer junto.
- Sem supervisor (VPS de demonstração) a seção mostra só a versão.

**Voltar à mão** (se a tela disser que falhou): na pasta do servidor,
`sed -i 's#^IMAGE=.*#IMAGE=<imagem anterior>#' .env && docker compose up -d`;
o compose anterior está em `backups/docker-compose-<data>.yml` e o banco em
`backups/antes-da-atualizacao-<data>.sql.gz`
(`gunzip -c ... | docker compose exec -T db psql -U minha_automacao minha_automacao`
num banco recriado).

## Diagnóstico das variáveis (`bin/ma-env`)

Para conferir o `.env` ou o ambiente do servidor, use o `ma-env` da pasta da instalação, que mostra o nome, se
está definida e o tamanho, com os valores secretos mascarados (URL com senha sai com `***`):

```bash
cd /opt/minha-automacao
sudo ./ma-env                # o .env
sudo ./ma-env --container    # o ambiente do container web
```

**Nunca** `env`, `printenv`, `cat .env` ou `docker inspect` num diagnóstico: eles imprimem as senhas. Como trocar
cada segredo: `docs/segredos.md`.

## Imagem pronta para mini PC (gravar e ligar)

Para o integrador: gravar o SSD, escrever o código da central num arquivo, ligar e ver a casa entrar na central,
sem teclado, sem monitor e sem rodar nada à mão (issues#156). Serve para **mini PC x86_64 com UEFI** (o hardware de
[hardware.md](hardware.md)). Para Raspberry Pi 4 e Pi 5, a imagem é outra, com o mesmo primeiro boot: seção
"Imagem pronta para Raspberry Pi 4 e Pi 5", abaixo.

### Baixar e conferir

Cada estável `vX.Y.Z` tem, na release do GitHub (Releases → a versão → Assets):

- `minha-automacao-vX.Y.Z-x86_64.img.xz` (o disco inteiro, comprimido);
- `minha-automacao-vX.Y.Z-x86_64.img.xz.sha256`.

Confira antes de gravar (o resultado tem que ser igual ao do `.sha256`):

```bash
sha256sum -c minha-automacao-vX.Y.Z-x86_64.img.xz.sha256         # Linux
shasum -a 256 minha-automacao-vX.Y.Z-x86_64.img.xz                # macOS
certutil -hashfile minha-automacao-vX.Y.Z-x86_64.img.xz SHA256    # Windows (compare com o .sha256)
```

### Gravar

- **balenaEtcher** (Windows, macOS, Linux): "Flash from file" → o `.img.xz` (não precisa descomprimir) → o SSD
  (num adaptador USB-SATA/NVMe) → "Flash".
- **dd** (Linux): `xz -dc minha-automacao-vX.Y.Z-x86_64.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress`
  (confira o `/dev/sdX` com `lsblk`: o `dd` apaga o disco inteiro).

O `.img.xz` tem ~1 GB e o disco gravado ~4,6 GB; no primeiro boot a partição do sistema cresce até o fim do SSD (o histórico e os backups usam o
disco todo).

### O código da central (`minha-automacao-codigo.txt`)

Na central, "Nova instalação" mostra um código como `ABCD-2345` (uso único, 7 dias). Depois de gravar, ainda com o
SSD no seu computador, crie na **partição EFI** do SSD (FAT, rótulo `MA-EFI`, ~512 MB; tem um
`LEIA-ME-MINHA-AUTOMACAO.txt` nela) o arquivo `minha-automacao-codigo.txt`:

```text
ABCD-2345
```

Primeira linha = o código, no mesmo formato da tela. Central que não é a padrão
(`https://central-automacao.minhasuite.com`): uma segunda linha com o endereço (`https://central.exemplo.com`).
Linha começada por `#` é comentário. O Bloco de Notas serve (BOM e fim de linha do Windows são aceitos, e
`minha-automacao-codigo.txt.txt`, de quem esconde as extensões, também).

Como abrir a partição EFI:

- **Linux**: o gerenciador de arquivos mostra `MA-EFI` ao religar o adaptador (ou `sudo mount /dev/sdX1 /mnt`).
- **macOS**: aparece como `MA-EFI` no Finder.
- **Windows**: o Windows não dá letra para partição EFI sozinho. No Prompt de Comando como administrador:
  `diskpart` → `list disk` → `select disk N` (o SSD, pelo tamanho) → `list partition` → `select partition 1` →
  `assign letter=M` → `exit`. Escreva o arquivo em `M:\` e, no fim, `diskpart` → `select volume M` →
  `remove letter=M`.

Sem o arquivo, o mini PC pergunta o código **na tela (tty1) por 120 s**, se houver monitor e teclado; sem resposta,
segue sem central. Em nenhum caso a pergunta segura a instalação.

### Ligar

Cabo de rede, energia, nada mais. **Secure Boot desligado** na BIOS/UEFI do mini PC (o kernel da imagem não é
assinado; a maioria dos mini PCs já vem assim) e boot pelo SSD. No primeiro boot (5 a 10 min, conforme o SSD):

1. a unit `minha-automacao-primeiro-boot` cresce a partição do sistema até o fim do SSD, carrega as imagens Docker
   que vêm dentro da imagem (`docker load`: sobe **sem internet** e sem login no GHCR) e roda o instalador
   (`/usr/local/sbin/minha-automacao-install`, o mesmo `install.sh`) com `MA_TAG` = a versão da imagem. Os
   segredos nascem aqui, na máquina, no `/opt/minha-automacao/.env`. Com o `.env` criado ela não roda mais:
   religar não troca segredo, não apaga dado e não reinstala;
2. a unit `minha-automacao-registro` espera o `/up` e registra na central com o código, pela mesma rake
   `integrador:registrar` do `MA_CODIGO` (código pelo ambiente, nunca no log). Aceito ou recusado de vez: o
   arquivo some da partição EFI e a unit não roda mais. Sem rede ou central fora do ar: tenta de novo a cada
   minuto, também depois de religar, e o arquivo fica;
3. abra **`http://minha-automacao.local`** (ou o IP que o roteador deu) num computador ou celular da mesma rede:
   cai na primeira configuração (conta do dono). A atualização do MA continua pela tela (Configurações → Sistema);
   a do Debian é sozinha (`unattended-upgrades`, só segurança, sem reiniciar). O kernel fica fora dela: o boot é
   por UKI (systemd-boot) gerada no build, que o pacote novo do kernel não refaz; kernel novo vem com imagem nova.

O que vem na imagem: Debian 13 mínimo, kernel e firmware de rede Realtek, Docker com o plugin Compose,
`avahi-daemon` (responde `minha-automacao.local`; o hostname é `minha-automacao`), `unattended-upgrades`, journal
no disco (até 200 MB, sobrevive a religar) e as
imagens dos serviços do compose sem `profiles` (app, Postgres, Mosquitto, go2rtc). **Não vem**: `.env`, token,
chave ou senha; root fica bloqueado, não há senha padrão nem usuário de login e o SSH não está instalado. A
manutenção é pela tela e pelo acesso remoto do MA (`docs/remote-access.md`). A tela do mini PC (tty1) não tem
login: mostra só a pergunta do código, o fim da instalação e o motivo do registro.

### Se não registrou

- Na central, a instalação não aparece em `/integrador`: ligue um monitor no mini PC (as mensagens do primeiro
  boot e do registro saem na tela) ou leia o journal pelo diagnóstico do suporte:
  `journalctl -u minha-automacao-registro` (e `-u minha-automacao-primeiro-boot`). O motivo aparece lá:
  "sem código", "a central recusou o código" (inválido, usado ou vencido: gere outro), "a central não respondeu;
  tento de novo" (rede).
- Recusado ou sem código: a instalação funciona normal; ligue à central pela **primeira configuração** (passo
  "Central do integrador") ou depois em **Configurações → Sistema → Central do integrador**, com um código novo.

### Gerar a imagem localmente

```bash
image/build.sh v1.2.3                # → image/out/minha-automacao-v1.2.3-x86_64.img.xz e .sha256
```

Precisa de podman (ou docker) e internet (pacotes do Debian). A imagem do app `ghcr.io/minhasuite/minha-automacao:<tag>`
é usada se já estiver na máquina; senão vem do GHCR (privado: `docker login ghcr.io` antes). O mkosi
(`image/mkosi/`: `mkosi.conf`, partições em `mkosi.repart/`, units e scripts em `mkosi.extra/`) roda num container
(`image/Containerfile`) com teto de 10 GB; no Fedora da suíte, pela fila: `minha-infra/bin/pesado -- image/build.sh v1.2.3`.
O build confere o rootfs gerado (`mkosi.finalize` → `image/mkosi/conferencia-seguranca.sh`, a mesma do Raspberry Pi: sem `.env`, `SECRET_KEY_BASE=…`, `INTEGRATOR_TOKEN=…`,
`ma_inst_…`, `ghp_…`, chave privada, conta com senha, `authorized_keys`, chave de host SSH nem `sshd`) e falha se achar; o relatório sai ao lado do
`.img.xz` (`…-conferencia-seguranca.txt`). Passou de 2 GiB (limite de anexo de release do GitHub) = erro.

**Na CI**: o job `imagem-sistema` do `ci-cd.yml` (`needs: build`) chama o `imagem-sistema.yml` só quando o ref é uma
tag estável `vX.Y.Z` (push da tag ou o dispatch do `promover-estavel.yml` na tag) e anexa o `.img.xz` e o `.sha256` à
release. À mão: Actions → "Imagem do sistema (mini PC)" → Run com uma estável já publicada (gerar de novo troca os
anexos). Um por vez (`concurrency`), container com 10 GB de teto e, no runner da suíte, pelo `bin/pesado`
(`vars.PESADO_BIN`).

**Teste de aceite em VM** (qemu + OVMF, sem teclado, pelo `bin/pesado`):
`image/testar-vm.sh <imagem.img.xz> <pasta> com-codigo|sem-codigo`. Sobe uma central de teste local
(`INTEGRATOR_HUB=1`, nunca a de produção), grava o código na partição EFI (`com-codigo`), liga a VM (4 GB) na
`virbr0` e numa rede do qemu em `198.51.100.0/24` (fora das faixas internas que o `SafeHttp` bloqueia), confere
`.local` (pelo `image/mdns-resolver.py`), `/up`, a primeira configuração, o registro e o resumo na central, o
arquivo apagado, a raiz crescida, o journal sem o código e, religando, o mesmo `.env` sem reinstalar. Apaga VM,
disco e central no fim; relatório, journal e capturas da tela ficam na pasta.

## Imagem pronta para Raspberry Pi 4 e Pi 5

O mesmo do mini PC num Raspberry Pi (issues#164): gravar, escrever o código da central num arquivo, ligar pelo cabo
e abrir `http://minha-automacao.local`, sem teclado e sem monitor. **Situação**: a imagem é gerada por emulação
na CI e conferida na estrutura; **Pi 4 e Pi 5 a confirmar em hardware** (o teste de aceite no aparelho é do usuário,
depois do merge).

### O que precisa

- **Raspberry Pi 5 ou Pi 4 (64 bits) com 4 GB ou mais; 8 GB recomendado.** Com 4 GB o instalador escolhe o perfil
  `leve` sozinho (seção "Perfil"). **Pi 3, Pi Zero e sistemas de 32 bits ficam de fora** (o MA com Postgres não
  cabe bem em 1 GB, e a imagem é só arm64).
- **SSD recomendado**: USB 3 no Pi 4; NVMe (HAT M.2) ou USB 3 no Pi 5. **Cartão SD funciona, mas não é
  recomendado** (o banco e o histórico gastam o cartão e deixam tudo lento). Para dar boot pelo SSD, o carregador do
  Pi precisa estar atualizado (Pi 5 e Pi 4 recentes já vêm assim; senão, o Raspberry Pi Imager tem "Misc utility
  images → Bootloader → USB Boot/NVMe Boot").
- **Rede por cabo** (DHCP do roteador). O Wi-Fi não é configurado pela imagem.
- Fonte oficial do Pi (5 V 5 A no Pi 5; 5 V 3 A no Pi 4).

### Baixar e conferir

Cada estável `vX.Y.Z` tem, na release do GitHub (Assets) e em
`https://downloads.minhasuite.com/minha-automacao/rpi/vX.Y.Z/` (as 2 últimas estáveis):

- `minha-automacao-vX.Y.Z-rpi-arm64.img.xz`;
- `minha-automacao-vX.Y.Z-rpi-arm64.img.xz.sha256`.

Confira como no mini PC (`sha256sum -c minha-automacao-vX.Y.Z-rpi-arm64.img.xz.sha256`, `shasum -a 256` no macOS,
`certutil -hashfile … SHA256` no Windows). Pelo Imager com o repositório abaixo, ele mesmo confere o SHA-256.

### Gravar

- **Raspberry Pi Imager** (recomendado): "Opções do aplicativo"/"App Options" → **Repositório personalizado** (Content
  Repository → Use custom URL) →
  `https://downloads.minhasuite.com/minha-automacao/rpi/rpi-imager.json`. Escolha o modelo (Pi 4 ou Pi 5), o sistema
  "Minha Automação vX.Y.Z" (sempre a última estável) e o SSD. O Imager **não oferece personalização** (usuário,
  senha, Wi-Fi, SSH) para esta imagem, de propósito: não há conta de login e a rede é pelo cabo.
- **balenaEtcher**: "Flash from file" → o `.img.xz` (não precisa descomprimir) → o SSD ou cartão → "Flash".
- **dd** (Linux): `xz -dc minha-automacao-vX.Y.Z-rpi-arm64.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress`
  (confira o `/dev/sdX` com `lsblk`).

### O código da central (`minha-automacao-codigo.txt`)

Depois de gravar, o computador mostra a partição de boot do Pi, **`bootfs`** (FAT, visível no Windows e no macOS
sem nada à mão; tem o `LEIA-ME-MINHA-AUTOMACAO.txt`). Crie nela o `minha-automacao-codigo.txt`, no mesmo formato do
mini PC (primeira linha o código da "Nova instalação", ex. `ABCD-2345`; segunda linha opcional com o endereço de
outra central). No primeiro boot ele é lido, usado e apagado no aceite ou na recusa de vez; sem rede, fica e o
registro tenta de novo a cada minuto.

Sem o arquivo, a pergunta do código no tty1 (120 s) só aparece **se houver teclado e monitor ligados**; sem eles,
segue direto. Sem código, a primeira configuração pede o código no passo "Central do integrador" (o mesmo da parte 1)
ou depois em Configurações → Sistema.

### Ligar

Cabo de rede, SSD, energia. No primeiro boot (10 a 20 min no Pi 4, menos no Pi 5 com NVMe):

1. o Raspberry Pi OS cresce a partição do sistema até o fim do disco (`rpi-resize`);
2. `minha-automacao-primeiro-boot` carrega as imagens arm64 guardadas (sem internet e sem login no GHCR) e roda o
   instalador na versão da imagem. Os segredos nascem aqui, uma vez só: religar não gera de novo, não apaga dado e
   não reinstala;
3. `minha-automacao-registro` espera o `/up` e registra na central com o código;
4. abra **`http://minha-automacao.local`** (ou o IP que o roteador deu).

São as mesmas units e scripts do mini PC (`image/mkosi/mkosi.extra`); o que muda no Pi está em
`/etc/minha-automacao/imagem.conf` (partição de boot em `/boot/firmware`, raiz crescida pelo próprio sistema,
pergunta no console só com teclado e monitor). Se não registrou: como no mini PC (`journalctl -u
minha-automacao-registro`).

O que vem na imagem: Raspberry Pi OS Lite 64 bits (Debian 13, kernel do Pi 4 e do Pi 5), Docker e o plugin Compose
do Debian com o mesmo `daemon.json` do mini PC, `avahi-daemon` (hostname `minha-automacao`), `unattended-upgrades`,
journal no disco e as imagens **arm64** dos serviços do compose sem `profiles` (app, `postgres:18-alpine`,
`eclipse-mosquitto:2.0.20`, `alexxit/go2rtc:1.9.9`; todas têm arm64, e o build falha se alguma vier de outra
arquitetura). As de perfil (ponte HomeKit, gravador de rádio, ponte Matter, voz) não vêm na imagem; a ponte Matter
ainda só tem imagem amd64. **Não vem**: `.env`, token, chave ou senha; root e o usuário técnico do pi-gen ficam
bloqueados (sem senha, sem shell, fora do sudo), sem SSH (o pacote sai), sem cloud-init e sem o assistente de
usuário do Raspberry Pi OS. O tty1 não tem login.

### Gerar a imagem localmente

```bash
image/rpi/build.sh v1.2.3   # → image/out/minha-automacao-v1.2.3-rpi-arm64.img.xz, .sha256, .os.json e a conferência
```

Precisa de podman, internet e **emulação do aarch64 no host**: `sudo dnf install -y qemu-user-static-aarch64 &&
sudo systemctl restart systemd-binfmt` (Fedora; registra o `qemu-aarch64` com a flag `F`, que o podman sem root
precisa; confira com `cat /proc/sys/fs/binfmt_misc/qemu-aarch64`). O build confere isso e o container
`--privileged` (chroot do pi-gen) antes de começar e para com a instrução. **Loop device não precisa**: a exportação
do pi-gen foi trocada pela do `image/rpi/export-image` + `image/rpi/montar-disco.sh` (FAT com mtools, ext4 com
`mke2fs -d`, MBR com `sfdisk`), que roda no podman sem root. Pré-requisitos do runner da CI: skill `runner-ci`.

Como é feito: `image/rpi/build.sh` baixa as imagens em `linux/arm64` direto para arquivo (skopeo, sem mexer nas
imagens da máquina), monta o estágio `image/rpi/stage-ma` com os arquivos do mini PC e roda o pi-gen
(`image/rpi/Containerfile`, commit fixo do ramo `arm64`, trixie) com stage0–stage2 (Lite) + o estágio do MA. A
conferência de segurança é a mesma do mini PC e o limite é o mesmo (2 GiB). No Fedora da suíte, pela fila:
`minha-infra/bin/pesado -- image/rpi/build.sh v1.2.3`.

**Na CI**:

- `imagem-arm64.yml` roda quando o CI/CD termina (`workflow_run`, concurrency própria; o CI/CD e os deploys não
  esperam por ele), no master e na estável, se o job `build` daquele run publicou a imagem. Builda o arm64 por
  emulação (`podman build --platform linux/arm64`, 10 GB de teto, `bin/pesado`), confere a arquitetura e o
  `RELEASE_TAG`, sobe como `:arm64-<versão>` e grava a lista amd64 + arm64 nas mesmas tags do build (master:
  `latest`, `sha-<sha>`, `vX.Y.Z-beta.N`, `latest-beta`; tag: `vX.Y.Z`, `latest-stable`) pela API do registro
  (`.github/scripts/ghcr-manifesto.sh`): o digest amd64 é o que o build publicou, sem rebuild. Tag flutuante que um
  build mais novo já moveu fica como está. Se falhar, a beta, a release e o amd64 continuam valendo.
- Na estável, depois do manifesto, chama o `imagem-rpi.yml` (também à mão: Actions → "Imagem do sistema (Raspberry
  Pi)" → Run com a tag): gera a imagem, anexa `.img.xz` e `.sha256` à release (gerar de novo troca os anexos) e
  publica o `.img.xz` e o `rpi-imager.json` em `/opt/downloads/minha-automacao/rpi/` na VPS (pasta `.part` e depois
  `mv`; ficam as 2 últimas estáveis; o JSON aponta para a mais nova, nunca para beta, com `devices` `pi5-64bit` e
  `pi4-64bit` e sem `init_format`). Um por vez, 10 GB de teto, `bin/pesado`.
