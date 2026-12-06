# Hardware de referência

O que comprar para instalar o Minha Automação num cliente: a máquina, o coordenador Zigbee e a lista de
conferência antes de entregar. Os números saem da pegada medida no **servidor piloto (notebook HP, 4 núcleos,
7,6 GB, SSD 120 GB)**, abaixo. Instalação e atualização: [instalacao.md](instalacao.md).

> **Situação (06/12/2026):** os mini PCs recomendados aqui **ainda não foram testados** com o MA. O teste num
> aparelho real (instalar, restaurar a casa piloto, medir 24 h) é a parte 2 e só começa quando o aparelho for
> comprado. Até lá, cada modelo vale como indicação pelo processador, pela memória e pelo disco, não como
> homologado.

## Requisitos

| | Mínimo | Recomendado |
|---|---|---|
| Processador | 64 bits (x86_64 ou arm64), 4 núcleos | x86_64 de 4 núcleos com AVX2 (Intel N100/N150 ou melhor) |
| Memória | **8 GB** (4 GB só em casa pequena sem câmera e sem aplicativo; ver abaixo) | **16 GB** |
| Disco | SSD de 128 GB (SATA ou NVMe) | SSD NVMe de 256 GB ou mais; 512 GB com gravação contínua de câmera |
| Rede | cabo (Ethernet) | cabo, com IP reservado no roteador |
| Refrigeração | sem ventoinha ou com ventoinha silenciosa, em lugar ventilado | sem ventoinha (passivo, carcaça de alumínio) |
| Energia | fonte na tomada, **sem bateria** | idem, com nobreak se a casa tem queda frequente |
| BIOS | opção de ligar sozinho quando a energia volta | idem, e sem suspensão ou hibernação |
| Sistema | Debian 12+, Ubuntu 22.04+ ou Raspberry Pi OS 64 bits | Debian 12 ou 13 |

**Nada de cartão SD nem eMMC pequena.** Cada leitura de sensor é uma gravação no Postgres; cartão SD e eMMC de 32 a
64 GB gastam rápido, travam com o disco cheio e são lentos para o banco. Mini PC que vem só com eMMC precisa de um
slot M.2 livre para o SSD, e o sistema vai no SSD.

### De onde sai cada número

- **Memória mínima de 8 GB.** No piloto, o MA inteiro (db, web, worker, mosquitto, go2rtc, supervisor) com o
  Zigbee2MQTT usa perto de **2,5 a 3 GB** numa casa de ~500 pontos. O sistema e o Docker somam algo como
  0,5 GB, e voz local (Whisper tiny + Piper) mais 0,5 GB: ~4 GB ocupados. Os outros ~4 GB ficam de cache do disco,
  que é o que deixa o Postgres rápido, e de folga para um aplicativo. Com 4 GB não sobra nada disso.
- **4 GB só em casa pequena.** A instalação vazia usa ~0,9 GB (tabela abaixo). Até ~150 pontos, sem câmera, sem
  aplicativo do catálogo e sem voz local, o MA cabe em 4 GB com ~2 GB de cache. Qualquer aplicativo "Pesado" ou
  câmeras abertas tiram essa folga: aí são 8 GB.
- **16 GB recomendados.** Os 8 GB acima mais um aplicativo pesado (1 a 3 GB), voz com o modelo maior (~1 GB) e
  câmeras abertas, ainda com cache para o banco. A diferença de preço entre o mini PC de 8 GB e o de 16 GB é pequena
  perto do custo de uma visita para trocar a máquina.
- **4 núcleos.** O piloto roda com carga média perto de 1 (dos 4) no dia a dia; o que esquenta e trava são os
  picos (deploy, pull de imagem, aplicativo novo, câmeras abertas). Com 4 núcleos, o pico não para a casa.
- **AVX2.** O processador do piloto é de 2010 e não tem AVX: o Whisper leva ~2,5 s numa frase curta só com o
  modelo menor, e o CompreFace não roda. N100/N150 têm AVX2.
- **SSD de 128 GB no mínimo.** O banco do piloto tem menos de 1 GB (18/11/2026: antes do corte, ~380 MB de cache
  velho eram 80% dele, ou seja, ~0,5 GB no total), os backups locais guardam 7 dias e as imagens do Docker ocupam alguns GB por
  aplicativo. O que enche o disco é gravação de câmera: uma câmera gravando o tempo todo a 2 Mbit/s escreve
  ~21 GB por dia. Sem gravação contínua, 128 GB sobram; com ela, dimensione pelos dias guardados.
- **Sem ventoinha e sem bateria.** O piloto é um notebook: desligou sozinho a 104 °C (limite do sistema em
  114 °C) e a bateria esconde a queda de energia até acabar. Ventoinha entope de poeira e é a primeira peça a
  quebrar numa máquina ligada o ano todo.

### O que pesa a mais

| O quê | Quanto | Fonte |
|---|---|---|
| Câmeras abertas (`CAMERA_PRELOAD=on`, `Cameras::Warmer`) | um RTSP aberto por câmera o tempo todo, ~100 kbit/s cada dentro do compose; CPU e calor contínuos no go2rtc e no DVR. Memória do go2rtc com elas abertas: **medição pendente** | [cameras.md](cameras.md), "Câmeras pré-carregadas" |
| Aplicativo "Pesado" do catálogo (`ram_mb` >= 1024, [aplicativos.md](aplicativos.md)) | CompreFace ~3 GB (exige AVX), Ollama ~2 GB, Scrypted ~1 GB | `config/apps/*.yml` |
| Voz local | Whisper `tiny-int8` + Piper ~0,5 GB; Whisper `small-int8` ~1 GB (só com AVX2) | [assistente.md](assistente.md) |
| IA local (Ollama) | modelo de 1,5 B: ~1,5 a 2 GB e alguns segundos por resposta numa CPU sem GPU | [assistente.md](assistente.md) |
| Gravação contínua | disco: ~21 GB por dia por câmera a 2 Mbit/s | conta acima |

Câmeras abertas vêm **desligadas** por padrão. No piloto, o primeiro desligamento por calor veio logo depois de
ligá-las (7 câmeras) junto com a instalação de um aplicativo. Só ligue com 16 GB, refrigeração boa e a temperatura
conferida depois.

## Pegada medida do servidor piloto

**Não houve medição nova nesta revisão do doc.** Os números são os já registrados no repo e no relatório da
migração, com a data de cada um. A medição completa (abaixo, "Medir de novo") fica pendente e entra junto com a
parte 2.

Máquina: notebook HP, 4 núcleos (processador de 2010, sem AVX), 7,6 GB, SSD 120 GB, Debian 13.

| Medida | Valor | Data e fonte |
|---|---|---|
| RAM do MA + Postgres + go2rtc + Zigbee2MQTT | ~2,5 a 3 GB | 13/11/2026, [assistente.md](assistente.md) |
| RAM do web | 2 processos Puma, ~300 MB cada | 11/2026, [desempenho.md](desempenho.md) |
| RAM da ponte Matter (`matter-bridge`, opcional) | ~87 MB parada, ~97 MB com 20 pontos; teto de 192 MB | 05/12/2026, na máquina de desenvolvimento (não no piloto), [integracoes.md](integracoes.md) |
| RAM por serviço (db, worker, mosquitto, go2rtc, supervisor, cada `ma-app-*`) | **pendente** | — |
| CPU | carga média perto de 1 (de 4) | 18/11/2026, antes do corte de trabalho de fundo em [desempenho.md](desempenho.md) |
| Disco usado | banco abaixo de 1 GB; uso total do SSD **pendente** | 18/11/2026, [desempenho.md](desempenho.md) |
| Escrita por segundo | **pendente** | — |
| Temperatura parado | 51 a 54 °C com base refrigerada; 81 a 96 °C sem ela | 18/11/2026 |
| Temperatura num deploy | ~72 °C com base refrigerada | 18/11/2026 |
| Temperatura no desligamento | 104 °C (limite do sistema em 114 °C), com 7 câmeras abertas e um aplicativo sendo instalado | 15/11/2026 |
| Consumo em watts | **pendente** (sem tomada com medição no servidor) | — |
| Primeira abertura do painel principal | ~2,3 s antes da otimização; estimada perto de 0,4 s depois | 11/2026, [desempenho.md](desempenho.md) |

Para comparação, a instalação **vazia** (sem aparelho), medida no computador de desenvolvimento em 06/12/2026:

| Serviço | RAM | CPU |
|---|---|---|
| web | 355 MB | 1,2% |
| worker | 436 MB | 1,9% |
| db | 101 MB | 0,7% |
| go2rtc | 15 MB | 0,0% |
| supervisor | 27 MB | 0,1% |
| mosquitto | 1 MB | 0,0% |
| **total** | **~0,9 GB** | **3,9%** |

### Régua: tamanho da casa piloto

| | Contagem |
|---|---|
| Pontos (no painel principal) | ~500 |
| Aparelhos Zigbee | 28 |
| Aparelhos Tuya na rede local | 12 |
| Câmeras (DVR) | 7 ou mais |
| Automações (no sistema anterior) | 59 |
| Aplicativos pesados | nenhum |

Contagens das migrações de 11/2026. A contagem direta no banco (aparelhos, pontos, câmeras, automações) fica
pendente com a medição nova.

### Medir de novo

Só leitura e só amostras curtas: sem deploy, sem instalar aplicativo, sem reiniciar serviço, sem mexer no `.env`
e nada que deixe carga contínua.

```bash
# na máquina de trabalho (amostra de 20 s de disco e CPU, docker stats, Postgres, fila)
DEPLOY_HOST=<usuário>@<servidor> DIAG_SAMPLE_S=20 bin/diagnostico-local > diagnostico.txt

# no servidor
docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}'
uptime; df -h /
for d in /sys/class/hwmon/hwmon*; do echo "$(cat $d/name) $(cat $d/temp*_input 2>/dev/null | tr '\n' ' ')"; done
cd /opt/minha-automacao && docker compose exec -T db psql -U minha_automacao -d minha_automacao -c \
  "SELECT (SELECT count(*) FROM devices) aparelhos, (SELECT count(*) FROM points) pontos,
          (SELECT count(*) FROM devices WHERE driver IN ('go2rtc','onvif')) cameras, (SELECT count(*) FROM automations) automacoes"
```

A temperatura é a mesma fonte do `ServerVitals` (Saúde → Servidor). Ao atualizar este doc, publique só contagens
e números agregados: nada de IP, nome de rede, nome de aparelho ou cômodo, token, MAC ou trecho do `.env`.

## Máquinas recomendadas

| | Mini PC de 8 GB | Mini PC de 16 GB (preferido) |
|---|---|---|
| Processador | Intel N100 ou N150, 4 núcleos, ~6 W, sem ventoinha | igual |
| Memória | 8 GB | 16 GB |
| Disco | SSD NVMe de 256 GB | SSD NVMe de 256 a 512 GB |
| Serve para | casa até o tamanho do piloto: ~500 pontos, câmeras sob demanda (só quando alguém olha), Zigbee, voz tiny, no máximo um aplicativo leve | casa maior que o piloto, câmeras abertas, gravação contínua, um ou mais aplicativos "Pesado", voz com modelo maior ou IA local |
| Faixa de preço (06/12/2026) | ~R$ 900 a 1.300 | ~R$ 1.300 a 1.900 |
| Situação | **ainda não testado** | **ainda não testado** |

- **Por que N100/N150:** é a linha de mini PC sem ventoinha mais fácil de achar no Brasil (lojas nacionais e
  importação), tem 4 núcleos x86_64 com AVX2, gasta pouco (~6 W de TDP) e roda Debian sem driver extra. Exemplos de
  linha: MeLE Quieter, e os fanless de carcaça de alumínio vendidos com outras marcas (Topton, CWWK e similares).
  Prefira o que tem **slot M.2 para SSD**, porta Ethernet e, se possível, memória em pente (SO-DIMM), que dá
  para trocar.
- **Preço:** estimativa de 06/12/2026, sem cotação em loja; muda rápido e depende do frete e do imposto de
  importação. Com o de 16 GB por volta de R$ 1.500, fique com ele; o de 8 GB é a opção mais barata para casa até o
  tamanho do piloto.
- **Raspberry Pi 5 com SSD** (NVMe pela placa M.2 ou SSD USB 3) continua aceito para casa pequena **sem câmeras**:
  o `install.sh` instala em arm64. Prefira o de 8 GB; o de 4 GB só nas condições do mínimo acima. Nunca com o
  sistema no cartão SD.

**Evite:**

- **Notebook**: a bateria esconde a queda de energia e envelhece ligada na tomada o tempo todo, e o calor fica
  preso na carcaça. É o caso do piloto: desligou por calor e derrubou a casa inteira.
- **Raspberry com cartão SD**: o cartão gasta com as gravações do banco e corrompe numa queda de energia.
- **Mini PC só com eMMC pequena** (32 a 64 GB) e sem slot M.2: lenta para o banco e enche com as imagens dos
  aplicativos.
- **Máquina com ventoinha barulhenta ou dentro de armário fechado sem ventilação**: mesmo sem ventoinha, o mini
  PC precisa de ar em volta.

## Coordenador Zigbee

O Zigbee2MQTT do MA aceita dois tipos de coordenador (o campo "Tipo" no aplicativo):

| Tipo | Chip | Pela USB | Pela rede (`tcp://IP:6638`) |
|---|---|---|---|
| `ember` | Silicon Labs EFR32 | Sonoff ZBDongle-E | Sonoff Dongle Max |
| `zstack` | Texas Instruments CC2652 | Sonoff ZBDongle-P | SLZB-06 |

- **Recomendado:** o tipo `ember` (ZBDongle-E pela USB, Dongle Max pela rede), que é o chip mais novo. O `zstack`
  (ZBDongle-P, SLZB-06) também funciona; escolha pelo que achar.
- **Pela USB** quando o servidor fica num lugar aberto e perto do meio da casa. Sempre com **extensão USB** (50 cm a
  1 m), com o coordenador longe da carcaça do servidor, do SSD e das portas USB 3, que atrapalham o sinal de
  2,4 GHz.
- **Pela rede** quando o servidor fica em rack, armário ou num canto da casa: o coordenador vai por cabo de rede
  para o meio da casa e o servidor fica onde for melhor para ele.
- Nenhum coordenador foi ligado ainda pelo aplicativo do MA na casa piloto; os modelos acima são os tipos que o
  código já aceita.

Para instalar e configurar, veja o Zigbee2MQTT em [aplicativos.md](aplicativos.md) e a seção "Zigbee" em
[integracoes.md](integracoes.md) (pareamento, nome e rede).

## Lista de conferência: preparar a máquina do cliente

- [ ] BIOS: ligar sozinho quando a energia volta ("Restore on AC power loss" / "State after G3" = ligado)
- [ ] BIOS e sistema: sem suspensão nem hibernação
- [ ] Sistema no SSD: Debian 12+ ou Ubuntu 22.04+ (Raspberry Pi OS 64 bits só no Pi 5 com SSD)
- [ ] Cabo de rede ligado e IP reservado no roteador do cliente
- [ ] `install.sh` rodado e a primeira configuração feita ([instalacao.md](instalacao.md))
- [ ] Cópia de backup fora do local ligada (`BACKUP_OFFSITE_URL` ou Google Drive) e a primeira cópia conferida
  ([backup.md](backup.md))
- [ ] Sinal de vida para a central do integrador (`INTEGRATOR_URL` e `INTEGRATOR_TOKEN`) e a instalação aparecendo
  nela ([PROPOSTA-integrador.md](PROPOSTA-integrador.md))
- [ ] Coordenador Zigbee na extensão USB ou pela rede, longe do servidor (acima)
- [ ] Depois de 24 h: temperatura conferida em Saúde → Servidor, abaixo de 85 °C (o MA avisa a partir de 95 °C)
