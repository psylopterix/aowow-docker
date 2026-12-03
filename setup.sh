#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

usage() {
  cat <<'EOF'
Usage: ./setup.sh [--extract]

Ensures the AoWoW container is running, optionally extracts MPQ client data
into setup/mpqdata, then runs the interactive aowow-setup helper inside the
container.

Options:
  --extract   Force the MPQ extraction prompt even if setup/mpqdata already has
              extracted locale folders.
  -h, --help  Show this help.

This script is interactive and must be run from a terminal.
EOF
}

# Parsed .env values, kept separate from the shell environment.
declare -A ENV_FILE_VALUES=()
ENV_FILE_LOADED=0

# Expand simple $VAR / ${VAR} references the way sourcing .env would. Shell
# variables win over earlier .env entries, matching docker compose precedence.
# Command substitutions and ${VAR:-default} are intentionally not supported.
expand_env_refs() {
  local value="$1" match name replacement i=0
  while [[ "$value" =~ \$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*) ]]; do
    i=$((i + 1))
    if [[ "$i" -gt 32 ]]; then
      break
    fi
    match="${BASH_REMATCH[0]}"
    name="${BASH_REMATCH[1]:-${BASH_REMATCH[2]}}"
    replacement=""
    if [[ -v "$name" ]]; then
      replacement="${!name}"
    elif [[ -n "${ENV_FILE_VALUES[$name]+x}" ]]; then
      replacement="${ENV_FILE_VALUES[$name]}"
    fi
    value="${value//"$match"/"$replacement"}"
  done
  printf '%s' "$value"
}

# Parse .env without sourcing it, so values with spaces, quotes, CRLF line
# endings, and inline comments work.
load_env_file() {
  if [[ "$ENV_FILE_LOADED" -eq 1 ]]; then
    return 0
  fi

  local line name value
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#$'\xef\xbb\xbf'}"
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue

    if [[ "$line" =~ ^export[[:space:]]+(.*)$ ]]; then
      line="${BASH_REMATCH[1]}"
    fi
    [[ "$line" == *=* ]] || continue

    name="${line%%=*}"
    name="${name%"${name##*[![:space:]]}"}"
    [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue

    value="${line#*=}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"

    if [[ "$value" =~ ^\"([^\"]*)\"[[:space:]]*(#.*)?$ ]]; then
      value="$(expand_env_refs "${BASH_REMATCH[1]}")"
    elif [[ "$value" =~ ^\'([^\']*)\'[[:space:]]*(#.*)?$ ]]; then
      value="${BASH_REMATCH[1]}"
    else
      value="${value%%[[:space:]]#*}"
      value="${value%"${value##*[![:space:]]}"}"
      value="$(expand_env_refs "$value")"
    fi

    ENV_FILE_VALUES["$name"]="$value"
  done < .env

  ENV_FILE_LOADED=1
}

# Read one key from the parsed .env. Values already present in the environment
# win, matching docker compose precedence.
read_env_value() {
  local key="$1"
  if [[ -v "$key" ]]; then
    return 0
  fi

  load_env_file
  if [[ -n "${ENV_FILE_VALUES[$key]+x}" ]]; then
    printf -v "$key" '%s' "${ENV_FILE_VALUES[$key]}"
  fi
}

FORCE_EXTRACT=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --extract)
      FORCE_EXTRACT=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ! -r .env ]]; then
  echo "ERROR: .env not found or not readable in $SCRIPT_DIR." >&2
  echo "Copy .env.example to .env, adjust it for your environment, then run ./setup.sh again:" >&2
  echo "  cp .env.example .env" >&2
  exit 1
fi

read_env_value WOW_DATA_DIR
read_env_value MPQ_LOCALES

if [[ ! -t 0 ]]; then
  echo "ERROR: ./setup.sh is interactive and requires a terminal (stdin is not a TTY)." >&2
  echo "Run it from an interactive shell, or use the docker compose commands in README.md directly." >&2
  exit 1
fi

trap 'printf "\n" >&2; echo "Aborted." >&2; exit 130' INT

wow_data_dir="${WOW_DATA_DIR:-}"
if [[ -z "${wow_data_dir//[[:space:]]/}" ]]; then
  echo "ERROR: WOW_DATA_DIR is not set in .env. Set it to your WoW 3.3.5a Data directory." >&2
  exit 1
fi

if ! command -v docker >/dev/null 2>&1; then
  echo "ERROR: docker is required but was not found in PATH." >&2
  exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "ERROR: 'docker compose' is required but not available." >&2
  exit 1
fi

KNOWN_LOCALES=(enus engb dede frfr eses esmx ruru kokr zhcn zhtw ptbr ptpt itit)

normalize_locale() {
  local s="${1,,}"
  s="${s//[^a-z0-9]/}"
  printf '%s' "$s"
}

is_known_locale() {
  local needle="${1,,}"
  local loc
  for loc in "${KNOWN_LOCALES[@]}"; do
    if [[ "$needle" == "$loc" ]]; then
      return 0
    fi
  done
  return 1
}

detect_host_locales() {
  local data_dir="$1"
  local -A seen=()
  local -a found=()

  if [[ ! -d "$data_dir" ]]; then
    return 0
  fi

  local entry base code
  while IFS= read -r -d '' entry; do
    base="$(basename "$entry")"
    code="${base,,}"
    if is_known_locale "$code" && [[ -z "${seen[$code]:-}" ]]; then
      seen["$code"]=1
      found+=("$base")
    fi
  done < <(find "$data_dir" -mindepth 1 -maxdepth 1 -type d -print0 | sort -z)

  if [[ ${#found[@]} -gt 0 ]]; then
    printf '%s\n' "${found[@]}"
  fi
}

join_by_comma() {
  local IFS=,
  printf '%s' "$*"
}

ensure_aowow_running() {
  local cid
  cid="$(docker compose ps -q aowow 2>/dev/null || true)"
  if [[ -n "$cid" ]]; then
    local running
    running="$(docker inspect -f '{{.State.Running}}' "$cid" 2>/dev/null || true)"
    if [[ "$running" == "true" ]]; then
      echo "-> aowow service is already running."
      return 0
    fi
  fi

  echo "-> Starting aowow service..."
  docker compose up -d aowow
}

mpqdata_has_locales() {
  local cid
  cid="$(docker compose ps -q aowow 2>/dev/null || true)"
  if [[ -z "$cid" ]]; then
    return 1
  fi

  docker compose exec -T aowow sh -c '
    dir=/var/www/html/setup/mpqdata
    [ -d "$dir" ] || exit 1
    for loc in "$@"; do
      if [ -d "$dir/$loc" ]; then
        exit 0
      fi
    done
    exit 1
  ' sh "${KNOWN_LOCALES[@]}" >/dev/null 2>&1
}

# Set by prompt_for_locales. Kept as a global so the interactive prompt runs in
# the main shell, where the INT trap is active.
SELECTED_LOCALES_CSV=""

prompt_for_locales() {
  local data_dir="$1"
  shift
  local -a detected=("$@")
  local -A detected_codes=()
  local loc code
  for loc in "${detected[@]}"; do
    code="$(normalize_locale "$loc")"
    detected_codes["$code"]="$loc"
  done

  local default_value=""
  if [[ -n "${MPQ_LOCALES:-}" && "${MPQ_LOCALES//[[:space:]]/}" != "" ]]; then
    default_value="$MPQ_LOCALES"
  else
    default_value="$(join_by_comma "${detected[@]}")"
  fi

  echo >&2
  echo "Locales found in WOW_DATA_DIR ($data_dir):" >&2
  printf '  - %s\n' "${detected[@]}" >&2
  echo >&2

  local answer
  while true; do
    if [[ -n "$default_value" ]]; then
      read -r -p "Which locales should be extracted? [$default_value]: " answer || {
        echo >&2
        echo "ERROR: No input received; aborting." >&2
        exit 1
      }
    else
      read -r -p "Which locales should be extracted? " answer || {
        echo >&2
        echo "ERROR: No input received; aborting." >&2
        exit 1
      }
    fi

    if [[ -z "$answer" ]]; then
      answer="$default_value"
    fi

    # Split by comma/space
    local -a raw_parts=()
    local IFS=$' ,\t\n'
    read -r -a raw_parts <<< "$answer"

    if [[ ${#raw_parts[@]} -eq 0 ]]; then
      echo "WARNING: No locales entered. Please enter one or more locales from the detected list." >&2
      continue
    fi

    local -a invalid=()
    local -a selected=()
    local -A selected_codes=()
    local part normalized actual
    for part in "${raw_parts[@]}"; do
      [[ -z "$part" ]] && continue
      normalized="$(normalize_locale "$part")"
      if [[ -z "$normalized" ]]; then
        continue
      fi
      actual="${detected_codes[$normalized]:-}"
      if [[ -z "$actual" ]]; then
        invalid+=("$part")
        continue
      fi
      if [[ -z "${selected_codes[$normalized]:-}" ]]; then
        selected_codes["$normalized"]=1
        selected+=("$actual")
      fi
    done

    if [[ ${#invalid[@]} -gt 0 ]]; then
      echo "WARNING: The following locale(s) are not present in WOW_DATA_DIR or are unknown: $(join_by_comma "${invalid[@]}")" >&2
      echo "Detected locales: $(join_by_comma "${detected[@]}")" >&2
      echo "Please enter only locales from the detected list." >&2
      continue
    fi

    if [[ ${#selected[@]} -eq 0 ]]; then
      echo "WARNING: No valid locales selected. Please enter one or more detected locales." >&2
      continue
    fi

    SELECTED_LOCALES_CSV="$(join_by_comma "${selected[@]}")"
    return 0
  done
}

run_mpq_extraction() {
  local data_dir="${WOW_DATA_DIR:-}"
  if [[ ! -d "$data_dir" ]]; then
    echo "ERROR: WOW_DATA_DIR '$data_dir' does not exist or is not a directory." >&2
    exit 1
  fi

  mapfile -t detected_locales < <(detect_host_locales "$data_dir")
  if [[ ${#detected_locales[@]} -eq 0 ]]; then
    echo "ERROR: No client locales detected in WOW_DATA_DIR '$data_dir'." >&2
    echo "Expected locale subdirectories such as enUS, enGB, or deDE inside the Data folder." >&2
    exit 1
  fi

  prompt_for_locales "$data_dir" "${detected_locales[@]}"
  local selected_csv="$SELECTED_LOCALES_CSV"
  echo
  echo "-> Running MPQ extraction for locales: $selected_csv"
  MPQ_LOCALES="$selected_csv" docker compose --profile tools run --rm -T mpq-extractor
  echo "-> MPQ extraction completed."
}

ensure_aowow_running

should_extract=0
if [[ "$FORCE_EXTRACT" -eq 1 ]]; then
  should_extract=1
elif mpqdata_has_locales; then
  echo "-> Existing extracted locale folders found in setup/mpqdata; skipping MPQ extraction."
  echo "   Use ./setup.sh --extract to force extraction."
else
  echo "-> No extracted locale folders found in setup/mpqdata."
  should_extract=1
fi

if [[ "$should_extract" -eq 1 ]]; then
  run_mpq_extraction
fi

echo
echo "-> Running aowow-setup inside the aowow container..."
docker exec -it aowow aowow-setup
