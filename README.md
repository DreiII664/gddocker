# Recommended setup
- Clone the repository into your system.

- Edit `version.txt` to match the current version of godot you're using.

- Run the setup script for your system.

- Into any of your godot projects, create a `docker_compose.yml` and paste the content below and change `<godot_version>` to the version you put on version.txt before:
```
services:
  godot:
    image: godot-android:<godot_version>
    privileged: true
    volumes:
      - .:/project
      - gradle-cache:/root/.gradle
      - nuget-cache:/root/.nuget
      - /dev/bus/usb:/dev/bus/usb
      - adb-keys:/root/.android
    environment:
      - ADB_CONNECT=${ADB_CONNECT:-}
      - GODOT_ANDROID_KEYSTORE_RELEASE_PATH=/project/secrets/release.keystore
      - GODOT_ANDROID_KEYSTORE_RELEASE_USER=${KEYSTORE_USER}
      - GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD=${KEYSTORE_PASSWORD}

volumes:
  gradle-cache:
    name: godot-gradle-cache
  nuget-cache:
    name: godot-nuget-cache
  adb-keys:
    name: godot-adb-keys
```

Don't forget to copy the action script to the root of your godot project

by copying the `docker_compose.yml` and `action` file for all projects using the same godot version, they will share the same docker container.

Changing `version.txt` will create another image inside docker environment.

# Docker Actions and Entrypoint

## 1. Overview

This project uses Docker to run Godot commands from an isolated environment with all dependencies installed and pre-configured, simplifying the development, building, and deployment process.

Two scripts are responsible for this workflow:

- **`action`**: The main script executed from the host machine. It prepares the Android device connection and forwards the requested action to Docker.
- **`entrypoint.sh`**: The script executed inside the Docker container. It receives the requested action and runs the corresponding Godot commands.

All commands should be executed from the project's root directory.

## 2. Using `action`

The `action` script is the main interface for interacting with the Docker environment.

### Syntax

```bash
action <action>
```

The script performs the following steps:

1. Requests administrator authentication using `sudo`.
2. Checks whether `adb` and `docker` are installed and available in the system PATH.
3. Detects an Android device connected through USB.
4. Retrieves the device's IP address.
5. Enables ADB over TCP/IP on port `5555`, if it is not already enabled.
6. Connects to the device through its IP address.
7. Starts the Docker container and forwards the requested action:

The `ADB_CONNECT` environment variable is exported so that the container can use the Android device connection.

### Examples

```bash
# Import project resources
action import

# Build C# solutions
action build

# Export a debug APK
action export-debug

# Export a release APK
action export-release

# Open a shell inside the container
action shell
```

## 3. Entrypoint (`entrypoint.sh`)

The entrypoint runs inside the Docker container and determines which operations should be performed based on the received action.

It also handles Android export templates, APK installation, application startup, and log collection.

### Available Actions

| Action | Description |
|---|---|
| `import` | Imports project resources using Godot in headless mode. |
| `build` | Imports resources and compiles the C# solutions. |
| `export-debug` | Prepares Android templates, imports resources, builds C# solutions, and exports a debug APK. Automatically deploys the APK unless disabled. |
| `deploy` | Installs an existing APK on the connected Android device and starts the application. |
| `export-release` | Prepares Android templates, imports resources, builds C# solutions, and exports a release APK. |
| `shell` | Opens an interactive Bash shell inside the container. |
| `publish` | Prepares Android templates and executes `./terminal-utils/publish.sh godot`. |

### Export Arguments

The `export-debug` and `export-release` actions accept two optional arguments:

```bash
action export-debug [preset] [filename]
action export-release [preset] [filename]
```

- **preset:** The Godot export preset name. Defaults to `Android`.
- **filename:** The output APK filename.

The docker image has it's own generated debug keystore file. When you publish your game you must use your own release keystore. Use `gen_release_key` action for this.


Default output files:

```text
bin/Android/game-debug.apk
bin/Android/game-release.apk
```

Examples of actions:

```bash
# Export using the default preset and filename
action export-debug

# Export using a custom preset
action export-debug Quest

# Export using a custom preset and filename
action export-debug Quest my-game.apk

# Export a release APK with a custom filename
action export-release Android production.apk
```

### Additional Environment Variables

| Variable | Description |
|---|---|
| `ADB_CONNECT` | Android device IP and port used for ADB over TCP/IP. Automatically configured by `action`. |
| `NO_DEPLOY` | When set to `1`, prevents automatic APK installation after a debug export. |

Example:

```bash
# Export a debug APK without installing it
NO_DEPLOY=1 action export-debug
```

## 4. Android Deployment and Logs

When `export-debug` is executed, the entrypoint automatically attempts to install and launch the generated APK.

The deployment process:

1. Connects to the Android device using `ADB_CONNECT`, if provided.
2. Detects an authorized ADB device.
3. Retrieves the APK package name using `aapt2`.
4. Installs or updates the application.
5. Starts the application.
6. Waits for the game process to start.
7. Collects the application's logs.

The log collection process filters common Godot, Mono, and .NET messages, excluding some known non-critical messages.

Press `CTRL+C` to stop log collection.

If no authorized Android device is available inside the container, deployment is skipped.

## 5. Important Notes

- Always execute `action` from the project's root directory.
- The `action` script must have execution permission:

```bash
chmod +x action
```

- The `entrypoint.sh` script is executed automatically by Docker Compose when the `godot` service starts.
- Android deployment requires ADB to be available and the device to have USB debugging enabled and authorized.
- Debug exports deploy automatically by default. Release exports do not.
- APK files are stored inside `bin/Android/`.
- Log files are stored inside `logs/`.

## 6. Typical Workflow

A typical development workflow looks like this:

```bash
# Import project resources
action import

# Compile C# solutions
action build

# Export, install, launch, and monitor the debug APK
action "export-debug <preset>"

action deploy
```

This approach keeps Godot operations inside Docker while allowing Android device communication to be managed through the host system.

# Version exchange
When changing `version.txt`, you need to rebuild to download new dependencies.
