#!/usr/bin/env bash
# Capturas de tela das lojas, com aparelhos de demonstração (nenhuma TV real).
#   scripts/store-screenshots.sh ios <udid-do-simulador> <pasta>   # ex.: iphone-6.9, ipad-13
#   scripts/store-screenshots.sh android <serial-do-emulador>      # ajusta para 1200×2400 (Play: lado maior ≤ 2× o menor)
# Saída em build/store_screenshots/<pasta>/.
source "$(dirname "$0")/_common.sh"
ensure_deps

PLATFORM="${1:?ios|android}"
DEVICE="${2:?id do simulador/emulador}"
DRIVE=(flutter drive --driver=test_driver/integration_test.dart --target=integration_test/store_screenshots_test.dart -d "$DEVICE")

case "$PLATFORM" in
  ios)
    NAME="${3:?nome da pasta (ex.: iphone-6.9)}"
    OUT="build/store_screenshots/$NAME"
    xcrun simctl boot "$DEVICE" 2>/dev/null || true
    xcrun simctl bootstatus "$DEVICE" -b >/dev/null
    log "Capturando em $OUT"
    # Sem SIM_UDID: o driver só é chamado ao fim do teste, então a captura por
    # simctl repetiria a última tela. Usa-se a imagem devolvida pelo Flutter.
    SCREENSHOT_DIR="$OUT" "${DRIVE[@]}"
    xcrun simctl shutdown "$DEVICE" || true
    ;;
  android)
    require magick
    OUT="build/store_screenshots/android-telefone"
    log "Capturando em $OUT"
    SCREENSHOT_DIR="$OUT" "${DRIVE[@]}"
    for f in "$OUT"/*.png; do
      bg="$(magick "$f" -format "%[pixel:p{5,5}]" info:)"
      magick "$f" -background "$bg" -gravity center -extent 1200x2400 "$f"
    done
    ;;
  *) die "plataforma desconhecida: $PLATFORM (ios|android)" ;;
esac
ok "Capturas em $OUT:"; ls -la "$OUT"
