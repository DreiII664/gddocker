#!/usr/bin/env bash
set -euo pipefail

source /etc/godot-env
# Returns to the host user everything created by the container as root.
fix_ownership() {
  if [ "$(id -u)" = "0" ] && [ -n "${HOST_UID:-}" ]; then
    find /project -xdev -user 0 \
      -exec chown -h "${HOST_UID}:${HOST_GID:-${HOST_UID}}" {} + 2>/dev/null || true
  fi
}
# EXIT covers normal completion and errors (set -e); INT/TERM cover CTRL+C for logcat.
trap fix_ownership EXIT
trap 'exit 130' INT TERM

TEMPLATES="/root/.local/share/godot/export_templates/${VERSION_STR}"

setup_android_template() {
  if [ ! -d android/build ]; then
    echo ">> Installing the Android Gradle template..."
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

  # Optional: adb over Wi-Fi
  if [ -n "${ADB_CONNECT:-}" ]; then
    adb connect "${ADB_CONNECT}" >/dev/null || true
  fi

  local serial
  serial="$(adb devices | awk 'NR>1 && $2=="device" {print $1; exit}')"

  if [ -z "${serial}" ]; then
    echo ">> No authorized adb device. Skipping deploy."
    if adb devices | awk 'NR>1 && $2=="unauthorized"' | grep -q .; then
      echo "   'unauthorized' device: put on the headset and accept 'Allow USB debugging'."
    fi
    return 0
  fi

  local pkg
  pkg="$("${AAPT2}" dump packagename "${apk}")"

  echo ">> Installing ${pkg} on ${serial}..."
  adb -s "${serial}" install -r -d "${apk}"

  echo ">> Starting..."

  local component
  component="$(adb -s "${serial}" shell cmd package resolve-activity --brief "${pkg}" | tail -n 1 | tr -d '\r')"

  if [[ "${component}" == */* ]]; then
    adb -s "${serial}" shell am start -n "${component}"
  else
    adb -s "${serial}" shell monkey -p "${pkg}" -c android.intent.category.LAUNCHER 1
  fi

  
  # Waits for the game process to start
  echo ">> Waiting for the game process..."

  local pid=""

  for i in {1..50}; do
    pid="$(adb -s "${serial}" shell pidof -s "${pkg}" 2>/dev/null | tr -d '\r' || true)"

    if [ -n "${pid}" ]; then
      break
    fi

    sleep 0.4
  done

  if [ -z "${pid}" ]; then
    echo ">> Could not find the game process."
    echo ">> Check that the application started correctly."
    echo ">> Latest Android logs:"
    adb -s "${serial}" logcat -d -t 50 -v time
    return 1
  fi

  
   echo ">> Process found: ${pid}"

   # Creates the logs folder
   mkdir -p "logs"

   # Filename: year-month-day-hour-minute.log
   local log_file="./logs/$(date '+%Y-%m-%d-%H-%M').log"

   echo ">> Saving logs to: ${log_file}"
   echo ">> Following basic Godot logs (CTRL+C to stop)..."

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

# If a single argument containing spaces is received (e.g., "export-debug Quest"),
# split it into multiple arguments based on spaces.
if [ "$#" -eq 1 ]; then
  read -r -a _args <<< "$1"
  set -- "${_args[@]}"
fi

case "${1:-help}" in
  import)
    godot --headless --import
    ;;
  build)
    godot --headless --import || true     # the first import generates .godot/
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
  deploy)   # only installs an already exported APK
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
    echo "Usage: import | build | export-debug [preset] [file] | export-release [preset] [file] | shell"
    ;;
esac

