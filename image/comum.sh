#!/usr/bin/env bash
# Partes comuns das imagens prontas (image/build.sh, mini PC x86_64; image/rpi/build.sh, Raspberry Pi 4/5 arm64).
# Só funções: quem chama faz `source "$AQUI/comum.sh"` (ou ../comum.sh).

# Limite do .img.xz: anexo de release do GitHub (2 GiB). MA_LIMITE_BYTES troca.
MA_LIMITE_PADRAO=2147483648

# Nome completo da imagem (o podman pede; o docker load na máquina entende os dois).
qualificar() {
  local r="$1" primeiro="${1%%/*}"
  if [[ "$r" != */* ]]; then echo "docker.io/library/$r"
  elif [[ "$primeiro" != *.* && "$primeiro" != *:* && "$primeiro" != localhost ]]; then echo "docker.io/$r"
  else echo "$r"; fi
}

# Imagens que a imagem pronta guarda: as dos serviços sem `profiles:` do compose ($1), fora a do app (${IMAGE...}),
# já qualificadas, uma por linha. As de perfil (homekit-bridge, flasher, matter-bridge, voz...) não vão.
imagens_do_compose() {
  local i
  awk '
    function fecha() { if (svc != "" && img != "" && !perfil) print img; svc = ""; img = ""; perfil = 0 }
    /^services:/ { dentro = 1; next }
    dentro && /^[^ #]/ { fecha(); dentro = 0 }
    dentro && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { fecha(); svc = $1; next }
    dentro && /^    image:/ { img = $2 }
    dentro && /^    profiles:/ { perfil = 1 }
    END { fecha() }' "$1" | grep -v '^\${IMAGE' | sort -u | while read -r i; do qualificar "$i"; done
}

# Tamanho do .img.xz ($1) contra o limite ($2, bytes). Falha com a explicação.
conferir_limite() {
  local f="$1" limite="${2:-$MA_LIMITE_PADRAO}" tam
  tam=$(stat -c %s "$f")
  if [ "$tam" -gt "$limite" ]; then
    printf '\n\033[1;31mErro:\033[0m %s tem %s MiB e passa do limite de %s MiB (anexo de release do GitHub: 2 GiB). Diminua as imagens guardadas antes de publicar.\n' \
      "$(basename "$f")" "$((tam / 1048576))" "$((limite / 1048576))" >&2
    return 1
  fi
}
