# Proposta: distribuição do Minha Automação

Aprovada em 03/11/2026. Objetivo: o MA se instala e se mantém sozinho, como o
Home Assistant (HAOS, Container, imagem de VM), sem depender do
desenvolvedor.

## Onde estávamos

| Item | Estado em 03/11/2026 |
|---|---|
| Release | Tag `vX.Y.Z` à mão → imagem `:vX.Y.Z` + `:latest-stable` + release. Só existia a `v0.9.0` |
| Atualizar | Botão em Configurações → Sistema (backup, troca, volta sozinho). Testado |
| MA Docker | `install.sh` de um comando (Debian, Ubuntu, Raspberry Pi OS) |
| MAOS / ISO | Só o roteiro em `docs/instalacao.md` (06/12/2026: o `.img.xz` do mini PC saiu, etapa 3; 07/12/2026: o do Raspberry Pi 4/5, etapa 4) |

## Bloqueios (valem para todas as formas)

1. **Imagem privada**: o pacote do GHCR herda a visibilidade do repo. Decisão:
   deixar o **pacote público** agora (o código abre depois). É um clique do
   dono da organização (GitHub → Packages → minha-automacao → Change
   visibility); não há API.
2. **Só amd64**: o runner da WSL usa podman sem buildx. Decisão: **arm64 no
   próprio runner da WSL**, por emulação (qemu-user-static + `podman build
   --platform linux/arm64` e `podman manifest`), aceitando o build mais
   lento. Sai num job à parte, depois do amd64, para não atrasar o deploy.
   **Feito (issues#164, 07/12/2026)**: `imagem-arm64.yml` roda depois do CI/CD
   (`workflow_run`, concurrency própria), no master e na estável, e junta o
   arm64 ao digest amd64 que o build publicou num manifesto multi-arquitetura
   (mesmas tags, pela API do registro, sem rebuild). Pré-requisito do host do
   runner: binfmt do `qemu-aarch64` com a flag F (skill `runner-ci`). Como a
   release sai antes do arm64, o Atualizar não conta "sem imagem para este
   processador" como falha e tenta de novo na próxima janela.
3. **Imagens `:local`** (`homekit-bridge`, `flasher`, `matter-bridge`): passam
   a ser construídas e publicadas pelo CI em `ghcr.io/minhasuite/…`.
   **Feito para a `matter-bridge`** (issues#117, 05/12/2026): o job `build`
   publica `ghcr.io/minhasuite/minha-automacao-matter-bridge` com as mesmas
   tags da imagem principal, e o supervisor sobe a da versão em uso
   (`RELEASE_TAG`, cai para a `:local`). Faltam `homekit-bridge` e `flasher`.

## Etapas

### 1. Bloqueios
Pacote público, imagem multi-arquitetura (amd64 + arm64) e as três imagens
auxiliares no GHCR.

### 2. Release e atualização automáticas (feita nesta proposta)
- **Beta a cada master verde**: `vX.Y.Z-beta.N` (próximo patch da última
  estável + contador), imagem `:vX.Y.Z-beta.N` + `:latest-beta` e uma
  pré-release com as notas desde a anterior.
- **Estável toda segunda** (`promover-estavel.yml`, 10h de Brasília): a beta
  que a central do integrador diz estar **apta** vira `vX.Y.Z` (mesmo commit)
  e o CI/CD da tag publica `:vX.Y.Z` + `:latest-stable` e a release. Apta
  (issues#144, 06/12/2026, no lugar das 48 h de idade) = ao menos um piloto a
  roda há N dias (padrão 3, editável em `/integrador`) e nenhuma falha dela foi
  registrada em piloto algum (atualização para ela que voltou ou falhou, fila
  parada ou Saúde com erro abertas depois do início; sem sinal, calor, disco,
  internet e backup não contam). O passo consulta `GET
  <vars.INTEGRATOR_URL>/api/v1/integrador/promocao` com o
  `secrets.INTEGRATOR_PROMOTION_TOKEN`; central fora do ar, resposta não 2xx
  ou nenhuma apta = não promove, avisa no log e sai 0. Manual pelo Actions:
  a beta informada também precisa ser a apta, salvo com `forcar` (exige a
  beta e grava "(forçada, sem aval da central)" na tag). Mudança grande = tag
  `vX.Y.0` à mão.
- **Canal por servidor** (Configurações → Sistema): Estável ou Beta. Servidor
  ligado a uma central do integrador recebe o canal dela pelo grupo
  (issues#144: Piloto no Beta, Cliente no Estável; `Integrator.channel` vale
  acima do `storage/update-settings.json`), e a tela mostra o seletor
  desabilitado com "definido pelo integrador". Só o canal muda: "atualizar
  sozinho" continua do servidor. A casa do Herlon fica no Beta (piloto).
- **Atualizar sozinho**: janela de 2 h (padrão 3h–5h), estável só com 2 dias
  de publicada, beta na hora; usa o mesmo `bin/ma-update` (backup, troca, volta
  sozinho). Versão que voltou ou falhou não é tentada de novo sozinha.
- **Aviso** a dono e administradores no fim de toda atualização (sozinha ou
  pelo botão).
- **Comparação de versões**: beta abaixo da estável do mesmo número; quem roda
  `X.Y.Z-beta.N` não "atualiza" para a `X.Y.Z` (é uma beta anterior
  promovida, e voltar código pode desfazer migração).

### 3. Imagem x86 e de VM, depois a ISO
- Base Debian mínima gerada por script (mkosi), com Docker, as imagens do
  compose já carregadas, `avahi` (`minha-automacao.local`) e o serviço de
  primeiro boot que gera os segredos (nunca na imagem).
- Saídas por release: `.img.xz` (mini PC, gravar no SSD), `.qcow2` (Proxmox)
  e `.ova` (VirtualBox/VMware), com SHA-256.
  - **Feito (issues#156, 06/12/2026)**: o `.img.xz` do mini PC (x86_64, UEFI)
    com o `.sha256`, gerado por `image/build.sh <tag>` (mkosi, Debian 13) e
    anexado pela CI a toda release estável `vX.Y.Z` (job `imagem-sistema`).
    Primeiro boot instala sozinho, cresce a raiz até o fim do SSD e registra na
    central do integrador pelo `minha-automacao-codigo.txt` da partição EFI
    (ou pelo console, 120 s). Roteiro de uso em `docs/instalacao.md`
    ("Imagem pronta para mini PC").
  - **Pendentes**: `.qcow2`, `.ova` e a ISO com preseed (abaixo).
- ISO: Debian que se instala sozinho (preseed) e sai igual à imagem.
- Atualização do sistema: `unattended-upgrades` do Debian; a do MA, pela tela.

### 4. Raspberry Pi (depende do arm64)
- `pi-gen` com um estágio do MA, `.img.xz` para Pi 4/5 e um JSON de
  repositório para o Raspberry Pi Imager.
- **Feito (issues#164, 07/12/2026)**: `image/rpi/build.sh <tag>` (pi-gen,
  Raspberry Pi OS Lite 64 bits, trixie) gera
  `minha-automacao-<tag>-rpi-arm64.img.xz` com as imagens arm64 do compose e o
  mesmo primeiro boot do mini PC (código no `minha-automacao-codigo.txt` da
  partição `bootfs`, pergunta no tty1 só com teclado e monitor). Disco montado
  sem loop device (roda no podman sem root). Só na estável: `imagem-rpi.yml`
  anexa `.img.xz` e `.sha256` à release e publica o `.img.xz` e o
  `rpi-imager.json` em `downloads.minhasuite.com/minha-automacao/rpi/` (as 2
  últimas estáveis). Roteiro em `docs/instalacao.md` ("Imagem pronta para
  Raspberry Pi 4 e Pi 5"). Pi 3 e 32 bits ficam de fora.
- **Modelos: Pi 4 e Pi 5 a confirmar em hardware** (teste de aceite do usuário
  num Pi 4 ou 5, depois do merge). A imagem é gerada por emulação na CI; em
  07/12/2026 só a estrutura foi conferida (specs, disco montado sem loop device
  num rootfs de teste e o manifesto num registro local): o primeiro build de
  verdade espera o binfmt do aarch64 no host do runner (skill `runner-ci`).

### Depois (fora agora)
- Sistema imutável com duas partições e atualização atômica (Buildroot +
  RAUC, como o HAOS): só se a base Debian der problema de manutenção.

## Teste de aceite

- Etapa 2: um master verde gera a beta; a casa (canal Beta, sozinho ligado)
  atualiza na janela e o push avisa; a promoção cria a estável e um servidor
  no canal Estável a recebe dois dias depois.
- Etapas 3 e 4: gravar, ligar sem teclado, abrir pelo `.local`, passar a
  primeira configuração e atualizar pela tela para a próxima versão.
