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

gen_release_key() {
  local env_file=".env"

  # --- .env check: abort if missing (and create a template) ---
  if [ ! -f "${env_file}" ]; then
    echo ">> ERROR: ${env_file} not found in the project root." >&2
    echo ">> Creating a template at ${env_file}..." >&2

    cat > "${env_file}" <<'EOF'
RELEASE_KEYSTORE_PASSWORD=password123
RELEASE_KEY_ALIAS=releasekey
RELEASE_KEY_DNAME=CN=my name,O=company,C=US
RELEASE_KEY_VALIDITY=10000
EOF
    chmod 600 "${env_file}"

    echo ">> Template created. Edit ${env_file} with your real values and run gen_release_key again." >&2
    return 1
  fi

  local dir="secrets"
  local keystore="${dir}/${1:-release.keystore}"
  local key_alias="${RELEASE_KEY_ALIAS:-releasekey}"
  local dname="${RELEASE_KEY_DNAME:-CN=Release,O=MyCompany,C=BR}"
  local validity="${RELEASE_KEY_VALIDITY:-10000}"

  mkdir -p "${dir}"

  if [ -f "${keystore}" ]; then
    echo ">> ${keystore} already exists. Refusing to overwrite it."
    echo "   Delete it manually if you really want to generate a new one."
    return 1
  fi

  # Password: environment variable or interactive prompt
  local pass="${RELEASE_KEYSTORE_PASSWORD:-}"
  if [ -z "${pass}" ]; then
    if [ ! -t 0 ]; then
      echo ">> No TTY available. Set RELEASE_KEYSTORE_PASSWORD." >&2
      return 1
    fi
    local pass2=""
    read -rsp "Keystore password (min. 6 chars): " pass; echo
    read -rsp "Confirm password: " pass2; echo
    if [ "${pass}" != "${pass2}" ]; then
      echo ">> Passwords do not match." >&2
      return 1
    fi
  fi

  if [ "${#pass}" -lt 6 ]; then
    echo ">> The password must have at least 6 characters." >&2
    return 1
  fi

  echo ">> Generating release keystore at ${keystore}..."
  KS_PASS="${pass}" keytool -genkeypair -v \
    -keystore "${keystore}" \
    -storetype PKCS12 \
    -storepass:env KS_PASS \
    -alias "${key_alias}" \
    -keyalg RSA -keysize 2048 \
    -validity "${validity}" \
    -dname "${dname}"

  chmod 600 "${keystore}"

  echo ">> Done: ${keystore} (alias: ${key_alias})"
  echo "   Keep a backup and add 'secrets/' to .gitignore."
}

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
    gen_release_key)
    gen_release_key "${2:-}"
    ;;
  *)
    echo "Usage: import | build | export-debug [preset] [file] | export-release [preset] [file] | shell"
    ;;
esac

