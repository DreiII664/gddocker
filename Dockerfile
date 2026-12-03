FROM ubuntu:24.04
SHELL ["/bin/bash", "-c"]

ARG GODOT_RELEASE=stable
ARG ANDROID_CMDLINE_TOOLS=11076708
ENV DEBIAN_FRONTEND=noninteractive

# Versão do Godot vem de gddocker/version.txt (fonte única)
COPY gddocker/version.txt /etc/godot-version.txt

# --- 1. Pacotes base: .NET 8, JDK 17 e libs que o Godot headless precisa ---
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl wget unzip zip git \
      dotnet-sdk-8.0 \
      openjdk-17-jdk-headless \
      libfontconfig1 libgl1 libx11-6 libxcursor1 libxi6 libxrandr2 libxinerama1 \
    && rm -rf /var/lib/apt/lists/*

ENV JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1

# --- 2. Godot mono (editor + templates, mesma versão exata) ---
# Grava a versão completa em /etc/godot-env para o entrypoint.sh usar
RUN set -eu; \
    GODOT_VERSION="$(tr -d '[:space:]' < /etc/godot-version.txt)"; \
    GODOT_BASE="https://github.com/godotengine/godot-builds/releases/download/${GODOT_VERSION}-${GODOT_RELEASE}"; \
    \
    wget -q "${GODOT_BASE}/Godot_v${GODOT_VERSION}-${GODOT_RELEASE}_mono_linux_x86_64.zip" -O /tmp/godot.zip; \
    unzip -q /tmp/godot.zip -d /opt && rm /tmp/godot.zip; \
    mv "/opt/Godot_v${GODOT_VERSION}-${GODOT_RELEASE}_mono_linux_x86_64" /opt/godot; \
    ln -s "/opt/godot/Godot_v${GODOT_VERSION}-${GODOT_RELEASE}_mono_linux.x86_64" /usr/local/bin/godot; \
    \
    wget -q "${GODOT_BASE}/Godot_v${GODOT_VERSION}-${GODOT_RELEASE}_mono_export_templates.tpz" -O /tmp/tpl.zip; \
    mkdir -p /root/.local/share/godot/export_templates; \
    unzip -q /tmp/tpl.zip -d /tmp/tpl; \
    mv /tmp/tpl/templates "/root/.local/share/godot/export_templates/${GODOT_VERSION}.${GODOT_RELEASE}.mono"; \
    rm -rf /tmp/tpl /tmp/tpl.zip; \
    \
    echo "VERSION_STR=${GODOT_VERSION}.${GODOT_RELEASE}.mono" > /etc/godot-env

# --- 3. Android SDK (cmdline-tools + componentes) ---
ENV ANDROID_HOME=/opt/android-sdk
ENV ANDROID_SDK_ROOT=${ANDROID_HOME}
RUN mkdir -p ${ANDROID_HOME}/cmdline-tools \
 && wget -q https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS}_latest.zip -O /tmp/cmd.zip \
 && unzip -q /tmp/cmd.zip -d ${ANDROID_HOME}/cmdline-tools \
 && mv ${ANDROID_HOME}/cmdline-tools/cmdline-tools ${ANDROID_HOME}/cmdline-tools/latest \
 && rm /tmp/cmd.zip

ENV PATH=${PATH}:${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools

# Lê ndkVersion, targetSdk e buildTools do config.gradle embutido nos templates,
# instala os componentes e, por fim, o CMake exigido pelo NDK.
RUN set -eu; \
    GODOT_VERSION="$(tr -d '[:space:]' < /etc/godot-version.txt)"; \
    TPL="/root/.local/share/godot/export_templates/${GODOT_VERSION}.${GODOT_RELEASE}.mono/android_source.zip"; \
    CFG="$(unzip -p "$TPL" config.gradle)"; \
    get() { printf '%s\n' "$CFG" | sed -nE "s/^[[:space:]]*$1[[:space:]]*:[[:space:]]*'?([^',]+)'?,?.*/\1/p" | head -n1; }; \
    NDK_VERSION="$(get ndkVersion)"; \
    TARGET_SDK="$(get targetSdk)"; \
    BUILD_TOOLS_VERSION="$(get buildTools)"; \
    echo "ndk=$NDK_VERSION targetSdk=$TARGET_SDK buildTools=$BUILD_TOOLS_VERSION"; \
    [ -n "$NDK_VERSION" ] && [ -n "$TARGET_SDK" ] && [ -n "$BUILD_TOOLS_VERSION" ] \
      || { echo "Falha ao ler config.gradle" >&2; exit 1; }; \
    yes | sdkmanager --licenses >/dev/null || true; \
    sdkmanager "platform-tools" "cmdline-tools;latest" \
      "build-tools;${BUILD_TOOLS_VERSION}" \
      "platforms;android-${TARGET_SDK}" \
      "ndk;${NDK_VERSION}"; \
    \
    TOOLCHAIN="${ANDROID_HOME}/ndk/${NDK_VERSION}/build/cmake/android.toolchain.cmake"; \
    [ -f "$TOOLCHAIN" ] || { echo "Toolchain não encontrado: $TOOLCHAIN" >&2; exit 1; }; \
    CMAKE_MIN="$(sed -nE 's/^[[:space:]]*cmake_minimum_required\([[:space:]]*VERSION[[:space:]]+([0-9]+\.[0-9]+(\.[0-9]+)?).*/\1/Ip' "$TOOLCHAIN" | head -n1)"; \
    [ -n "$CMAKE_MIN" ] || { echo "cmake_minimum_required não encontrado em $TOOLCHAIN" >&2; exit 1; }; \
    CMAKE_MAJMIN="$(printf '%s' "$CMAKE_MIN" | cut -d. -f1,2)"; \
    CMAKE_VERSION="$(sdkmanager --list 2>/dev/null \
      | grep -oE "cmake;${CMAKE_MAJMIN//./\\.}\.[0-9.]+" \
      | sort -uV | tail -n1 | cut -d';' -f2)"; \
    [ -n "$CMAKE_VERSION" ] || { echo "Nenhum cmake ${CMAKE_MAJMIN}.x disponível no sdkmanager" >&2; exit 1; }; \
    echo "cmake mínimo=$CMAKE_MIN -> instalando cmake;${CMAKE_VERSION}"; \
    sdkmanager "cmake;${CMAKE_VERSION}"; \
    \
    printf 'NDK_VERSION=%s\nTARGET_SDK=%s\nBUILD_TOOLS_VERSION=%s\nCMAKE_VERSION=%s\n' \
      "$NDK_VERSION" "$TARGET_SDK" "$BUILD_TOOLS_VERSION" "$CMAKE_VERSION" > /etc/android-versions.env

# --- 4. Debug keystore + editor settings pré-configurados ---
RUN mkdir -p /root/.android && keytool -genkeypair -v \
      -keystore /root/.android/debug.keystore -storepass android -keypass android \
      -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 \
      -dname "CN=Android Debug,O=Android,C=US"

# editor_settings: o nome final usa major.minor da versão do Godot (ex.: 4.7.2 -> 4.7)
COPY gddocker/editor_settings-x.x.tres /tmp/editor_settings.tres
RUN set -eu; \
    GODOT_VERSION="$(tr -d '[:space:]' < /etc/godot-version.txt)"; \
    GODOT_MAJMIN="$(printf '%s' "$GODOT_VERSION" | cut -d. -f1,2)"; \
    mkdir -p /root/.config/godot; \
    mv /tmp/editor_settings.tres "/root/.config/godot/editor_settings-${GODOT_MAJMIN}.tres"

COPY gddocker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

WORKDIR /project
ENTRYPOINT ["entrypoint.sh"]
CMD ["help"]
