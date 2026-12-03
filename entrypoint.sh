#!/usr/bin/env bash
set -euo pipefail

source /etc/godot-env
# Devolve ao usuário do host tudo que o container criou como root.
fix_ownership() {
  if [ "$(id -u)" = "0" ] && [ -n "${HOST_UID:-}" ]; then
    find /project -xdev -user 0 \
      -exec chown -h "${HOST_UID}:${HOST_GID:-${HOST_UID}}" {} + 2>/dev/null || true
  fi
}
# EXIT cobre fim normal e erro (set -e); INT/TERM cobrem o CTRL+C do logcat.
trap fix_ownership EXIT
trap 'exit 130' INT TERM

TEMPLATES="/root/.local/share/godot/export_templates/${VERSION_STR}"

setup_android_template() {
  if [ ! -d android/build ]; then
    echo ">> Instalando template Gradle do Android..."
    mkdir -p android/build
    unzip -q "${TEMPLATES}/android_source.zip" -d android/build
    echo "${VERSION_STR}" > android/.build_version
  fi
}

APK_DIR="bin/Android"
source /etc/android-versions.env
AAPT2="${ANDROID_HOME}/build-tools/${BUILD_TOOLS_VERSION}/aapt2"


deploy_to_device() {
  local apk="$1"

  # Opcional: adb por Wi-Fi
  if [ -n "${ADB_CONNECT:-}" ]; then
    adb connect "${ADB_CONNECT}" >/dev/null || true
  fi

  local serial
  serial="$(adb devices | awk 'NR>1 && $2=="device" {print $1; exit}')"

  if [ -z "${serial}" ]; then
    echo ">> Nenhum dispositivo adb autorizado. Pulando deploy."
    if adb devices | awk 'NR>1 && $2=="unauthorized"' | grep -q .; then
      echo "   Dispositivo 'unauthorized': coloque o headset e aceite 'Permitir depuração USB'."
    fi
    return 0
  fi

  local pkg
  pkg="$("${AAPT2}" dump packagename "${apk}")"

  echo ">> Instalando ${pkg} em ${serial}..."
  adb -s "${serial}" install -r -d "${apk}"

  echo ">> Iniciando..."

  local component
  component="$(adb -s "${serial}" shell cmd package resolve-activity --brief "${pkg}" | tail -n 1 | tr -d '\r')"

  if [[ "${component}" == */* ]]; then
    adb -s "${serial}" shell am start -n "${component}"
  else
    adb -s "${serial}" shell monkey -p "${pkg}" -c android.intent.category.LAUNCHER 1
  fi

  
  # Aguarda o processo do jogo iniciar
  echo ">> Aguardando processo do jogo..."

  local pid=""

  for i in {1..50}; do
    pid="$(adb -s "${serial}" shell pidof -s "${pkg}" 2>/dev/null | tr -d '\r' || true)"

    if [ -n "${pid}" ]; then
      break
    fi

    sleep 0.4
  done

  if [ -z "${pid}" ]; then
    echo ">> Não foi possível localizar o processo do jogo."
    echo ">> Verifique se o aplicativo iniciou corretamente."
    echo ">> Últimos logs do Android:"
    adb -s "${serial}" logcat -d -t 50 -v time
    return 1
  fi

  
   echo ">> Processo encontrado: ${pid}"

   # Cria a pasta de logs
   mkdir -p "logs"

   # Nome do arquivo: ano-mes-dia-hora-minuto.log
   local log_file="./logs/$(date '+%Y-%m-%d-%H-%M').log"

   echo ">> Salvando logs em: ${log_file}"
   echo ">> Acompanhando logs básicos do Godot (CTRL+C para encerrar)..."

   adb -s "${serial}" logcat -v brief \
     --pid="${pid}" \
     "Godot:V" \
     "godot:V" \
     "Mono:V" \
     "monodroid:V" \
     "*:I" \
     | tee "${log_file}"
}
#     | grep --line-buffered -E "Godot|godot|Mono|monodroid|System\\.|Exception|Error|ERROR|Warning|WARNING" \

# Se receber um único argumento contendo espaços (ex.: "export-debug Quest"),
# separa em vários argumentos com base nos espaços.
if [ "$#" -eq 1 ]; then
  read -r -a _args <<< "$1"
  set -- "${_args[@]}"
fi

case "${1:-help}" in
  import)
    godot --headless --import
    ;;
  build)
    godot --headless --import || true     # primeira importação gera .godot/
    godot --headless --build-solutions --quit
    ;;
  export-debug)
    setup_android_template
    godot --headless --import || true
    godot --headless --build-solutions --quit
    mkdir -p "${APK_DIR}"
    out="${APK_DIR}/${3:-game-debug.apk}"
    godot --headless --export-debug "${2:-Android}" "${out}" --quit
    if [ "${NO_DEPLOY:-0}" != "1" ]; then
      deploy_to_device "${out}"
    fi
    ;;
  deploy)   # só instala um APK já exportado
    deploy_to_device "${APK_DIR}/${2:-game-debug.apk}"
    ;;
  export-release)
    setup_android_template
    godot --headless --import || true
    godot --headless --build-solutions --quit
    mkdir -p "${APK_DIR}"
    godot --headless --export-release "${2:-Android}" "${APK_DIR}/${3:-game-release.apk}"
    ;;
  shell)
    bash || true
    ;;
  *)
    echo "Uso: import | build | export-debug [preset] [arquivo] | export-release [preset] [arquivo] | shell"
    ;;
esac

