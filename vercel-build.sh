#!/bin/bash
# Build de Flutter Web en Vercel (su imagen no trae Flutter: se descarga en cada build).
# En el servidor Docker/IIS se sigue usando deploy/update-frontend.ps1 con base-href /app_mesaayuda/.
set -euo pipefail

FLUTTER_CHANNEL="${FLUTTER_CHANNEL:-stable}"
FLUTTER_DIR="$HOME/flutter"

# Flutter necesita unzip/xz para bajar el SDK de Dart; la imagen de Vercel (Amazon Linux 2023) puede no traerlos.
if ! command -v unzip >/dev/null 2>&1; then
  dnf install -y unzip xz which >/dev/null 2>&1 || yum install -y unzip xz which >/dev/null 2>&1 || true
fi

if [ ! -x "$FLUTTER_DIR/bin/flutter" ]; then
  git clone --depth 1 -b "$FLUTTER_CHANNEL" https://github.com/flutter/flutter.git "$FLUTTER_DIR"
fi
export PATH="$FLUTTER_DIR/bin:$PATH"

flutter config --no-analytics --enable-web >/dev/null
flutter --version
flutter pub get

# En Vercel la app vive en la raiz del dominio: base-href "/".
flutter build web --release \
  --base-href / \
  --pwa-strategy=none \
  --no-tree-shake-icons \
  --dart-define=USE_MOCK=false \
  --dart-define=API_BASE_URL="${API_BASE_URL:-https://appsurgicorperu.com}"
