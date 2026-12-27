#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ "$(basename "$SCRIPT_DIR")" == "server" ]]; then
  BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
else
  BASE_DIR="$SCRIPT_DIR"
fi

# ==============================================================================
# CONFIGURACION BASE (todo queda junto a setup.sh / start.sh)
# ==============================================================================
MC_VERSION="${MC_VERSION:-}"              # Vacio = selector paginado
SERVER_DIR="${SERVER_DIR:-${BASE_DIR}/server}"
BACKUP_DIR="${BACKUP_DIR:-${BASE_DIR}/backups}"

SERVER_ZIP_URL="${SERVER_ZIP_URL:-}"      # URL directa .zip de mods o Server Pack
LOADER="${LOADER:-}"                      # fabric | forge | neoforge | vanilla
LOADER_VERSION="${LOADER_VERSION:-}"      # Vacio = ultima compatible

MOTD="${MOTD:-server script tomachiro}"
MAX_PLAYERS="${MAX_PLAYERS:-8}"
ONLINE_MODE="${ONLINE_MODE:-true}"
DIFFICULTY="${DIFFICULTY:-hard}"
PVP="${PVP:-true}"
RAM_RESERVE_OS_MB="${RAM_RESERVE_OS_MB:-2048}"
HEAP_MB="${HEAP_MB:-}"                    # Vacio = recomendacion automatica
START_NOW="${START_NOW:-n}"
ENABLE_SYSTEMD="${ENABLE_SYSTEMD:-n}"
CF_API_KEY="${CF_API_KEY:-}"

if [[ -f "${SCRIPT_DIR}/mods.list" ]]; then
  MODS_FILE="${MODS_FILE:-${SCRIPT_DIR}/mods.list}"
else
  MODS_FILE="${MODS_FILE:-${BASE_DIR}/mods.list}"
fi
SCREEN_SESSION="mc_server"
# ==============================================================================

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

has_cmd() { command -v "$1" >/dev/null 2>&1; }

ensure_base_deps() {
  if has_cmd curl && has_cmd wget && has_cmd unzip && has_cmd jq && has_cmd screen && has_cmd python3; then
    return 0
  fi
  if ! has_cmd apt-get; then
    echo "[error] Este script requiere un sistema basado en Debian/Ubuntu con apt-get." >&2
    exit 1
  fi
  sudo apt-get update -y
  sudo apt-get install -y curl wget unzip jq ufw screen apt-transport-https gpg ca-certificates python3
}

detect_java_version() {
  local mc="${MC_VERSION:-}"
  if [[ -z "$mc" && -f "${SERVER_DIR}/.mc_version" ]]; then
    mc="$(cat "${SERVER_DIR}/.mc_version")"
  fi
  mc="${mc:-1.21.1}"

  local major="" minor="" patch=""
  IFS='.' read -r major minor patch <<EOF
${mc}
EOF
  patch="${patch:-0}"

  if [[ "$major" -eq 1 && "$minor" -le 16 ]]; then
    echo "8"
  elif [[ "$major" -eq 1 && "$minor" -lt 20 ]]; then
    echo "17"
  elif [[ "$major" -eq 1 && "$minor" -eq 20 && "$patch" -le 4 ]]; then
    echo "17"
  elif [[ "$major" -eq 1 ]]; then
    echo "21"
  else
    echo "25"
  fi
}

install_java() {
  local ver target_bin codename
  ver="$(detect_java_version)"
  target_bin="/usr/lib/jvm/temurin-${ver}-jdk-amd64/bin/java"

  if [[ -x "$target_bin" ]]; then
    JAVA_BIN="$target_bin"
    return 0
  fi

  if ! has_cmd apt-get; then
    JAVA_BIN="$(command -v java || true)"
    [[ -n "$JAVA_BIN" ]] || { echo "[error] Instala Java ${ver} manualmente." >&2; exit 1; }
    return 0
  fi

  codename=""
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    codename="${VERSION_CODENAME:-${UBUNTU_CODENAME:-}}"
  fi
  if [[ -z "$codename" ]] && has_cmd lsb_release; then
    codename="$(lsb_release -cs 2>/dev/null || true)"
  fi
  if [[ -z "$codename" ]]; then
    echo "[error] No se pudo determinar el codename de la distro en install_java()." >&2
    exit 1
  fi

  local keyring="/usr/share/keyrings/adoptium.gpg"
  if [[ ! -f "$keyring" ]]; then
    curl -fsSL https://packages.adoptium.net/artifactory/api/gpg/key/public \
      | gpg --dearmor | sudo tee "$keyring" >/dev/null
  fi

  echo "deb [signed-by=$keyring] https://packages.adoptium.net/artifactory/deb ${codename} main" \
    | sudo tee /etc/apt/sources.list.d/adoptium.list >/dev/null
  sudo apt-get update -y
  sudo apt-get install -y "temurin-${ver}-jdk"

  if [[ -x "$target_bin" ]]; then
    JAVA_BIN="$target_bin"
  else
    JAVA_BIN="$(command -v java)"
  fi
  sudo update-alternatives --set java "$JAVA_BIN" >/dev/null 2>&1 || true
  echo "[java] Listo: Temurin ${ver} (${JAVA_BIN})"
}

fetch_catalogs() {
  echo "[api] Consultando versiones de Minecraft, Fabric, Forge y NeoForge..."
  curl -fsSL "https://launchermeta.mojang.com/mc/game/version_manifest_v2.json" > "${TMP_DIR}/mojang.json"
  curl -fsSL "https://meta.fabricmc.net/v2/versions/game" > "${TMP_DIR}/fabric_games.json"
  curl -fsSL "https://files.minecraftforge.net/net/minecraftforge/forge/promotions_slim.json" > "${TMP_DIR}/forge_promos.json"
  curl -fsSL "https://maven.neoforged.net/api/maven/versions/releases/net/neoforged/neoforge" > "${TMP_DIR}/neoforge_vers.json"

  python3 - "$TMP_DIR" <<'PY' > "${TMP_DIR}/versions_catalog.txt"
import json, os, sys

tmp = sys.argv[1]
mojang = json.load(open(os.path.join(tmp, "mojang.json")))
fabric_games = {x["version"] for x in json.load(open(os.path.join(tmp, "fabric_games.json"))) if x.get("stable")}
forge_promos = json.load(open(os.path.join(tmp, "forge_promos.json"))).get("promos", {})
neoforge_vers = json.load(open(os.path.join(tmp, "neoforge_vers.json"))).get("versions", [])

def has_forge(mc):
    return (f"{mc}-recommended" in forge_promos) or (f"{mc}-latest" in forge_promos)

def has_neoforge(mc):
    parts = mc.split(".")
    if len(parts) < 2 or parts[0] != "1":
        return False
    prefix = f"{parts[1]}.{parts[2] if len(parts) >= 3 else '0'}."
    return any(v.startswith(prefix) and "beta" not in v.lower() for v in neoforge_vers)

for v in mojang.get("versions", []):
    if v.get("type") != "release":
        continue
    mc = v["id"]
    loaders = []
    if mc in fabric_games:
        loaders.append("fabric")
    if has_forge(mc):
        loaders.append("forge")
    if has_neoforge(mc):
        loaders.append("neoforge")
    tag = "--".join([mc] + loaders) if loaders else f"{mc}--vanilla"
    print(f"{mc}|{','.join(loaders)}|{tag}")
PY
}

resolve_latest_loader_version() {
  local mc="$1" loader="$2"
  case "$loader" in
    fabric)
      curl -fsSL "https://meta.fabricmc.net/v2/versions/loader/${mc}" | jq -r '.[0].loader.version // empty' ;;
    forge)
      jq -r --arg mc "$mc" '.promos["\($mc)-recommended"] // .promos["\($mc)-latest"] // empty' "${TMP_DIR}/forge_promos.json" ;;
    neoforge)
      python3 - "$mc" "${TMP_DIR}/neoforge_vers.json" <<'PY'
import json, sys
mc, path = sys.argv[1], sys.argv[2]
parts = mc.split(".")
prefix = f"{parts[1]}.{parts[2] if len(parts) >= 3 else '0'}."
vers = [v for v in json.load(open(path)).get("versions", []) if v.startswith(prefix) and "beta" not in v.lower()]
print(vers[-1] if vers else "")
PY
      ;;
  esac
}

choose_loader_for_version() {
  local mc="$1" avail="$2"
  echo ""
  echo "Version elegida: ${mc}"
  if [[ -z "$avail" ]]; then
    LOADER="vanilla"
    LOADER_VERSION=""
    return
  fi

  local opts=()
  local old_ifs="$IFS"
  IFS=','
  read -r -a opts <<EOF
${avail}
EOF
  IFS="$old_ifs"

  echo "Loaders disponibles para ${mc}:"
  local idx=1 l
  for l in "${opts[@]}"; do
    echo "${idx}. ${l}"
    idx=$((idx + 1))
  done
  echo "${idx}. vanilla"
  read -r -p "Elige loader [1-${idx}]: " lchoice
  if ! [[ "$lchoice" =~ ^[0-9]+$ ]] || [[ "$lchoice" -lt 1 || "$lchoice" -gt "$idx" ]]; then
    echo "[error] Opcion de loader invalida." >&2
    exit 1
  fi
  if [[ "$lchoice" -eq "$idx" ]]; then
    LOADER="vanilla"
    LOADER_VERSION=""
  else
    LOADER="${opts[$((lchoice - 1))]}"
    LOADER_VERSION="$(resolve_latest_loader_version "$mc" "$LOADER")"
  fi
  echo "[ok] Seleccionado: ${mc} | ${LOADER} ${LOADER_VERSION}"
}

select_version_and_loader() {
  fetch_catalogs
  mapfile -t CATALOG < "${TMP_DIR}/versions_catalog.txt"
  local total="${#CATALOG[@]}" page_size=5 page=0
  local max_page=$(( (total - 1) / page_size ))

  while true; do
    clear || true
    echo "=========================================================="
    echo " Selecciona version de Minecraft (Pagina $((page + 1))/$((max_page + 1)))"
    echo "=========================================================="
    local start_idx=$(( page * page_size )) i idx line label
    for (( i=0; i<page_size; i++ )); do
      idx=$(( start_idx + i ))
      [[ "$idx" -ge "$total" ]] && break
      line="${CATALOG[$idx]}"
      label="${line##*|}"
      echo "$((i + 1)). ${label}"
    done
    echo "----------------------------------------------------------"
    echo "6. Pagina anterior"
    echo "7. Siguiente pagina"
    read -r -p "Opcion [1-7]: " choice

    case "$choice" in
      1|2|3|4|5)
        local pick_idx=$(( start_idx + choice - 1 ))
        if [[ "$pick_idx" -lt "$total" ]]; then
          local picked="${CATALOG[$pick_idx]}"
          MC_VERSION="${picked%%|*}"
          local rest="${picked#*|}"
          choose_loader_for_version "$MC_VERSION" "${rest%%|*}"
          break
        fi
        ;;
      6) [[ "$page" -gt 0 ]] && page=$((page - 1)) ;;
      7) [[ "$page" -lt "$max_page" ]] && page=$((page + 1)) ;;
      *) echo "Opcion invalida."; sleep 1 ;;
    esac
  done
}

calc_recommended_ram_mb() {
  local total_mb reserve_mb rec_mb
  total_mb=$(( $(awk '/MemTotal/ {print $2}' /proc/meminfo) / 1024 ))
  if [[ "$total_mb" -le 5120 ]]; then
    reserve_mb=1024
  elif [[ "$total_mb" -le 8192 ]]; then
    reserve_mb=1536
  else
    reserve_mb="$RAM_RESERVE_OS_MB"
  fi
  rec_mb=$(( total_mb - reserve_mb ))
  [[ "$rec_mb" -lt 1024 ]] && rec_mb=1024
  echo "$rec_mb"
}

load_existing_server_config() {
  local props="${SERVER_DIR}/server.properties"
  local jvm_args="${SERVER_DIR}/user_jvm_args.txt"
  local saved_cfg="${SERVER_DIR}/.server_config.env"

  if [[ -f "$saved_cfg" ]]; then
    # shellcheck disable=SC1090
    source "$saved_cfg"
  fi

  if [[ -f "$props" ]]; then
    local val
    val="$(awk -F= '/^motd=/{sub(/^motd=/,""); print; exit}' "$props")"
    [[ -n "$val" ]] && MOTD="$val"

    val="$(awk -F= '/^max-players=/{print $2; exit}' "$props")"
    [[ -n "$val" ]] && MAX_PLAYERS="$val"

    val="$(awk -F= '/^online-mode=/{print $2; exit}' "$props")"
    [[ -n "$val" ]] && ONLINE_MODE="$val"

    val="$(awk -F= '/^difficulty=/{print $2; exit}' "$props")"
    [[ -n "$val" ]] && DIFFICULTY="$val"
  fi

  if [[ -z "${HEAP_MB:-}" && -f "$jvm_args" ]]; then
    HEAP_MB="$(awk '/^-Xmx/{gsub(/^-Xmx|[Mm]$/,""); print; exit}' "$jvm_args")"
  fi
}

ask_server_options() {
  local mode="${1:-install}"
  local total_mb rec_mb default_heap input

  if [[ "$mode" == "reconfigure" ]]; then
    load_existing_server_config
  fi

  total_mb=$(( $(awk '/MemTotal/ {print $2}' /proc/meminfo) / 1024 ))
  rec_mb="$(calc_recommended_ram_mb)"
  default_heap="${HEAP_MB:-$rec_mb}"

  echo ""
  echo "=========================================================="
  echo " Configuracion rapida del servidor (Enter = mantener actual)"
  echo "=========================================================="

  if [[ "$mode" == "install" ]]; then
    read -r -p "1) URL de .zip de mods o Server Pack oficial [vacio = omitir]: " input
    SERVER_ZIP_URL="${input:-$SERVER_ZIP_URL}"
  else
    echo "1) URL de .zip de mods o Server Pack: omitido en reconfiguracion"
  fi

  read -r -p "2) Nombre del servidor (MOTD) [${MOTD}]: " input
  MOTD="${input:-$MOTD}"

  read -r -p "3) Maximo de jugadores [${MAX_PLAYERS}]: " input
  MAX_PLAYERS="${input:-$MAX_PLAYERS}"

  read -r -p "4) Modo online (true/false) [${ONLINE_MODE}]: " input
  ONLINE_MODE="${input:-$ONLINE_MODE}"

  read -r -p "5) Dificultad (easy/normal/hard) [${DIFFICULTY}]: " input
  DIFFICULTY="${input:-$DIFFICULTY}"

  echo "   RAM detectada: ${total_mb} MB | Recomendada: ${rec_mb} MB | Actual: ${default_heap} MB"
  read -r -p "6) Cantidad de RAM en MB [${default_heap}]: " input
  if [[ -z "$input" ]]; then
    HEAP_MB="$default_heap"
  elif [[ "$input" =~ ^[0-9]+$ ]] && [[ "$input" -ge 512 ]]; then
    HEAP_MB="$input"
  else
    echo "   [aviso] Valor invalido, se conserva: ${default_heap} MB"
    HEAP_MB="$default_heap"
  fi

  read -r -p "7) Iniciar el servidor al terminar? (s/n) [${START_NOW}]: " input
  START_NOW="${input:-$START_NOW}"
}

set_prop_kv() {
  local file="$1" key="$2" val="$3"
  if grep -q "^${key}=" "$file" 2>/dev/null; then
    sed -i "s|^${key}=.*|${key}=${val}|" "$file"
  else
    echo "${key}=${val}" >> "$file"
  fi
}

write_configs() {
  local heap_val="${HEAP_MB:-$(calc_recommended_ram_mb)}"
  mkdir -p "${SERVER_DIR}/mods"

  echo "eula=true" > "${SERVER_DIR}/eula.txt"
  [[ -n "$MC_VERSION" ]] && echo "$MC_VERSION" > "${SERVER_DIR}/.mc_version"

  touch "${SERVER_DIR}/server.properties"
  set_prop_kv "${SERVER_DIR}/server.properties" "motd" "$MOTD"
  set_prop_kv "${SERVER_DIR}/server.properties" "max-players" "$MAX_PLAYERS"
  set_prop_kv "${SERVER_DIR}/server.properties" "online-mode" "$ONLINE_MODE"
  set_prop_kv "${SERVER_DIR}/server.properties" "difficulty" "$DIFFICULTY"
  set_prop_kv "${SERVER_DIR}/server.properties" "pvp" "$PVP"
  set_prop_kv "${SERVER_DIR}/server.properties" "spawn-protection" "0"
  set_prop_kv "${SERVER_DIR}/server.properties" "view-distance" "8"
  set_prop_kv "${SERVER_DIR}/server.properties" "simulation-distance" "6"
  set_prop_kv "${SERVER_DIR}/server.properties" "sync-chunk-writes" "false"
  set_prop_kv "${SERVER_DIR}/server.properties" "network-compression-threshold" "256"
  set_prop_kv "${SERVER_DIR}/server.properties" "entity-broadcast-range-percentage" "80"

  if [[ -f "${SERVER_DIR}/user_jvm_args.txt" ]]; then
    sed -i "s|^-Xms.*|-Xms${heap_val}M|; s|^-Xmx.*|-Xmx${heap_val}M|" "${SERVER_DIR}/user_jvm_args.txt"
  else
    cat > "${SERVER_DIR}/user_jvm_args.txt" <<EOF
-Xms${heap_val}M
-Xmx${heap_val}M
-XX:+UseG1GC
-XX:+ParallelRefProcEnabled
-XX:MaxGCPauseMillis=200
-XX:+UnlockExperimentalVMOptions
-XX:+DisableExplicitGC
-XX:+AlwaysPreTouch
-XX:G1NewSizePercent=30
-XX:G1MaxNewSizePercent=40
-XX:G1HeapRegionSize=8M
-XX:G1ReservePercent=20
-XX:G1HeapWastePercent=5
-XX:G1MixedGCCountTarget=4
-XX:InitiatingHeapOccupancyPercent=15
-XX:G1MixedGCLiveThresholdPercent=90
-XX:G1RSetUpdatingPauseTimePercent=5
-XX:SurvivorRatio=32
-XX:+PerfDisableSharedMem
-XX:MaxTenuringThreshold=1
EOF
  fi

  cat > "${SERVER_DIR}/start.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
cd "\$(dirname "\$0")"
if [[ -f "run.sh" ]]; then
  exec bash run.sh nogui
fi
if [[ -f "fabric-server.jar" ]]; then
  exec "${JAVA_BIN:-java}" @user_jvm_args.txt -jar fabric-server.jar nogui
fi
exec "${JAVA_BIN:-java}" @user_jvm_args.txt -jar server.jar nogui
EOF
  chmod +x "${SERVER_DIR}/start.sh"

  cat > "${SERVER_DIR}/.server_config.env" <<EOF
MOTD=$(printf '%q' "$MOTD")
MAX_PLAYERS=$(printf '%q' "$MAX_PLAYERS")
ONLINE_MODE=$(printf '%q' "$ONLINE_MODE")
DIFFICULTY=$(printf '%q' "$DIFFICULTY")
PVP=$(printf '%q' "$PVP")
HEAP_MB=$(printf '%q' "$heap_val")
EOF

  echo "[ok] Configuracion aplicada (RAM: ${heap_val} MB | MOTD: ${MOTD} | Slots: ${MAX_PLAYERS})."
}

flatten_extracted_zip() {
  local extract_dir="$1" target_dir="$2"
  local entries count single_dir
  entries=("${extract_dir}"/*)
  count="${#entries[@]}"
  if [[ "$count" -eq 1 && -d "${entries[0]}" ]]; then
    single_dir="${entries[0]}"
    cp -rn "${single_dir}/." "$target_dir/"
  else
    cp -rn "${extract_dir}/." "$target_dir/"
  fi
}

download_loader_and_mods() {
  if [[ -n "$SERVER_ZIP_URL" ]]; then
    echo "[descarga] Descargando archivo zip..."
    mkdir -p "${TMP_DIR}/zip_out"
    curl -fsSL "$SERVER_ZIP_URL" -o "${TMP_DIR}/serverpack.zip"
    unzip -qo "${TMP_DIR}/serverpack.zip" -d "${TMP_DIR}/zip_out"
    flatten_extracted_zip "${TMP_DIR}/zip_out" "$SERVER_DIR"
  fi

  case "$LOADER" in
    fabric)
      local lver="${LOADER_VERSION:-$(resolve_latest_loader_version "$MC_VERSION" fabric)}"
      curl -fsSL "https://meta.fabricmc.net/v2/versions/loader/${MC_VERSION}/${lver}/1.0.1/server/jar" \
        -o "${SERVER_DIR}/fabric-server.jar" ;;
    forge)
      local fver="${LOADER_VERSION:-$(resolve_latest_loader_version "$MC_VERSION" forge)}"
      curl -fsSL "https://maven.minecraftforge.net/net/minecraftforge/forge/${MC_VERSION}-${fver}/forge-${MC_VERSION}-${fver}-installer.jar" \
        -o "${TMP_DIR}/installer.jar"
      (cd "$SERVER_DIR" && "$JAVA_BIN" -jar "${TMP_DIR}/installer.jar" --installServer) ;;
    neoforge)
      local nver="${LOADER_VERSION:-$(resolve_latest_loader_version "$MC_VERSION" neoforge)}"
      curl -fsSL "https://maven.neoforged.net/releases/net/neoforged/neoforge/${nver}/neoforge-${nver}-installer.jar" \
        -o "${TMP_DIR}/installer.jar"
      (cd "$SERVER_DIR" && "$JAVA_BIN" -jar "${TMP_DIR}/installer.jar" --installServer) ;;
    vanilla)
      local vurl sjar
      vurl="$(jq -r --arg id "$MC_VERSION" '.versions[] | select(.id == $id) | .url' "${TMP_DIR}/mojang.json")"
      sjar="$(curl -fsSL "$vurl" | jq -r '.downloads.server.url')"
      curl -fsSL "$sjar" -o "${SERVER_DIR}/server.jar" ;;
  esac

  if [[ -f "$MODS_FILE" && "$LOADER" != "vanilla" && -n "$LOADER" ]]; then
    while IFS= read -r raw || [[ -n "$raw" ]]; do
      line="$(echo "${raw%%#*}" | xargs)"
      [[ -z "$line" ]] && continue
      IFS=':' read -r src slug ver <<EOF
${line}
EOF
      ver="${ver:-$MC_VERSION}"
      if [[ "$src" == "modrinth" ]]; then
        meta="$(curl -fsSL "https://api.modrinth.com/v2/project/${slug}/version?game_versions=%5B%22${ver}%22%5D&loaders=%5B%22${LOADER}%22%5D" || true)"
        dl="$(printf '%s' "$meta" | jq -r '.[0].files[0].url // empty' 2>/dev/null || true)"
        fn="$(printf '%s' "$meta" | jq -r '.[0].files[0].filename // empty' 2>/dev/null || true)"
        if [[ -n "$dl" && -n "$fn" ]]; then
          curl -fsSL "$dl" -o "${SERVER_DIR}/mods/${fn}"
          echo "[mods] Modrinth -> ${fn}"
        else
          echo "[mods][WARN] Sin match para ${slug} (${ver}/${LOADER})"
        fi
      elif [[ "$src" == "curseforge" && -n "$CF_API_KEY" ]]; then
        dl="$(curl -fsSL -H "x-api-key: ${CF_API_KEY}" "https://api.curseforge.com/v1/mods/${slug}/files?gameVersion=${ver}" | jq -r '.data[0].downloadUrl // empty' 2>/dev/null || true)"
        if [[ -n "$dl" ]]; then
          fn="$(basename "${dl%%\?*}")"
          curl -fsSL "$dl" -o "${SERVER_DIR}/mods/${fn}"
          echo "[mods] CurseForge -> ${fn}"
        fi
      fi
    done < "$MODS_FILE"
  fi
}

stop_server_cleanly() {
  if has_cmd screen && screen -list | grep -q "\.${SCREEN_SESSION}[[:space:]]"; then
    echo "[stop] Guardando mundo y deteniendo ${SCREEN_SESSION}..."
    screen -S "$SCREEN_SESSION" -X stuff "save-all$(printf '\r')"
    sleep 3
    screen -S "$SCREEN_SESSION" -X stuff "stop$(printf '\r')"
    local i=0
    while screen -list | grep -q "\.${SCREEN_SESSION}[[:space:]]" && [[ "$i" -lt 30 ]]; do
      sleep 1
      i=$((i + 1))
    done
  fi
}

backup_world_and_configs() {
  stop_server_cleanly
  local stamp archive items=()
  stamp="$(date +%Y%m%d_%H%M%S)"
  mkdir -p "$BACKUP_DIR"
  archive="${BACKUP_DIR}/mc_backup_${stamp}.tar.gz"
  for p in world world_nether world_the_end server.properties mods config; do
    [[ -e "${SERVER_DIR}/${p}" ]] && items+=("$p")
  done
  if [[ "${#items[@]}" -gt 0 ]]; then
    tar -czf "$archive" -C "$SERVER_DIR" "${items[@]}"
    echo "[ok] Respaldo guardado en ${archive}"
  fi
}

install_systemd_service() {
  local svc="/etc/systemd/system/minecraft.service"
  sudo tee "$svc" >/dev/null <<EOF
[Unit]
Description=Minecraft Server (${SCREEN_SESSION})
After=network-online.target
Wants=network-online.target

[Service]
Type=forking
User=${USER}
WorkingDirectory=${SERVER_DIR}
ExecStart=/usr/bin/screen -dmS ${SCREEN_SESSION} bash -c "cd '${SERVER_DIR}' && exec bash '${SERVER_DIR}/start.sh'"
ExecStop=/usr/bin/screen -S ${SCREEN_SESSION} -X stuff "stop\r"
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable minecraft.service
  echo "[ok] Servicio systemd habilitado (minecraft.service)."
}

start_and_attach_console() {
  ensure_base_deps
  install_java
  if ! screen -list | grep -q "\.${SCREEN_SESSION}[[:space:]]"; then
    screen -dmS "$SCREEN_SESSION" bash -c "cd '${SERVER_DIR}' && exec bash '${SERVER_DIR}/start.sh'"
    sleep 2
  fi
  echo "Consola activa (salir sin apagar: Ctrl+A y luego D)."
  screen -r "$SCREEN_SESSION"
}

install_fresh() {
  ensure_base_deps
  if [[ -z "$MC_VERSION" ]]; then
    select_version_and_loader
  elif [[ -z "$LOADER" ]]; then
    fetch_catalogs
    local line avail=""
    line="$(grep -m1 "^${MC_VERSION}|" "${TMP_DIR}/versions_catalog.txt" || true)"
    [[ -n "$line" ]] && avail="$(echo "$line" | cut -d'|' -f2)"
    choose_loader_for_version "$MC_VERSION" "$avail"
  fi

  ask_server_options "install"

  mkdir -p "$SERVER_DIR/mods" "$BACKUP_DIR"
  install_java
  download_loader_and_mods
  write_configs

  if has_cmd ufw; then
    sudo ufw allow 22/tcp >/dev/null 2>&1 || true
    sudo ufw allow 25565/tcp >/dev/null 2>&1 || true
  fi

  if [[ "${ENABLE_SYSTEMD,,}" =~ ^(s|si|y|yes|true|1)$ ]]; then
    install_systemd_service
  fi

  echo "[ok] Instalacion completa en ${SERVER_DIR}"
  if [[ "${START_NOW,,}" =~ ^(s|si|y|yes|true|1)$ ]]; then
    start_and_attach_console
  fi
}

repair_install() {
  ensure_base_deps
  backup_world_and_configs
  [[ -z "$MC_VERSION" ]] && select_version_and_loader
  install_java
  download_loader_and_mods
  write_configs
  echo "[ok] Reparacion completada conservando mundos."
}

reinstall_clean() {
  backup_world_and_configs
  find "$SERVER_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  MC_VERSION=""
  LOADER=""
  LOADER_VERSION=""
  HEAP_MB=""
  install_fresh
}

has_existing_install() {
  [[ -f "${SERVER_DIR}/eula.txt" || -f "${SERVER_DIR}/server.properties" || -f "${SERVER_DIR}/fabric-server.jar" || -f "${SERVER_DIR}/run.sh" || -f "${SERVER_DIR}/server.jar" ]]
}

if has_existing_install; then
  echo "Instalacion detectada en: ${SERVER_DIR}"
  echo "1) Iniciar y ver la consola"
  echo "2) Configurar (server.properties / JVM / start.sh)"
  echo "3) Reparar (respalda + reinstala loader/mods sin borrar mundos)"
  echo "4) Reinstalar (respalda + limpia carpeta e instala desde cero)"
  read -r -p "Elige una opcion [1-4]: " opt
  case "$opt" in
    1) start_and_attach_console ;;
    2) ask_server_options "reconfigure"; write_configs ;;
    3) repair_install ;;
    4) reinstall_clean ;;
    *) echo "Opcion invalida." >&2; exit 1 ;;
  esac
else
  install_fresh
fi
