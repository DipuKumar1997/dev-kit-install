#!/usr/bin/env bash
set -Eeuo pipefail

# ───────────────────────────── 0. self-bootstrap (curl | bash) ───────
# Allows running directly via:
#   curl -fsSL https://raw.githubusercontent.com/DipuKumar1997/dev-kit-install/main/install.sh | bash
# with zero extra bootstrap files. If supporting files (lib/ui.sh, compose.yaml)
# are not present alongside this script, download/extract the kit first and re-exec.
_self_bootstrap() {
  local script_path="${BASH_SOURCE[0]:-}"
  local candidate_dir=""
  if [[ -n $script_path && -f $script_path ]]; then
    candidate_dir="$(cd -- "$(dirname -- "$script_path")" && pwd)"
  fi

  if [[ -n $candidate_dir && -f "$candidate_dir/lib/ui.sh" && -f "$candidate_dir/compose.yaml" ]]; then
    KIT_DIR="$candidate_dir"
    return 0
  fi

  # Reconnect stdin to /dev/tty so interactive prompts work when piped via `curl ... | bash`
  if [[ ! -t 0 && -e /dev/tty ]]; then
    exec </dev/tty
  fi

  local infra_repo="${EDUINNOVATE_INFRA_REPO:-DipuKumar1997/dev-kit-install}"
  local infra_ref="${EDUINNOVATE_INFRA_REF:-main}"
  local target_base="${EDUINNOVATE_KIT_DIR:-/opt/eduinnovate-kit}"
  local gh_user="${GITHUB_USER:-}"
  local gh_token="${GITHUB_TOKEN:-}"

  printf '\033[1;36m==>\033[0m Bootstrapping Eduinnovate deployment kit...\n'
  for req in curl tar; do
    command -v "$req" >/dev/null 2>&1 || {
      printf '\033[1;31m[ERROR]\033[0m Missing required command: %s\n' "$req" >&2
      exit 1
    }
  done

  local tmp_dir tmp_tar http_code
  tmp_dir="$(mktemp -d /tmp/eduinnovate-bootstrap.XXXXXX)"
  tmp_tar="$tmp_dir/kit.tar.gz"
  trap 'rm -rf "$tmp_dir"' RETURN

  while true; do
    local api_url="https://api.github.com/repos/${infra_repo}/tarball/${infra_ref}"
    local curl_args=(-sSL -w '%{http_code}' -o "$tmp_tar" -H 'Accept: application/vnd.github+json')
    [[ -z $gh_token ]] || curl_args+=(-H "Authorization: Bearer $gh_token")

    http_code="$(curl "${curl_args[@]}" "$api_url" 2>/dev/null || echo '000')"
    if [[ $http_code == '200' ]] && tar -tzf "$tmp_tar" >/dev/null 2>&1; then
      break
    fi

    if [[ $http_code == '401' || $http_code == '403' || $http_code == '404' ]]; then
      printf '\033[1;33m[WARN]\033[0m  Cannot access infrastructure repository \033[1m%s\033[0m (HTTP %s — private or not found).\n' "$infra_repo" "$http_code"
    else
      printf '\033[1;33m[WARN]\033[0m  Failed to download repository \033[1m%s\033[0m (HTTP %s).\n' "$infra_repo" "$http_code"
    fi

    if [[ ! -t 0 ]]; then
      printf '\033[1;31m[ERROR]\033[0m Non-interactive session. Export GITHUB_TOKEN (and optionally EDUINNOVATE_INFRA_REPO) and retry.\n' >&2
      exit 1
    fi

    local in_repo in_user in_token
    read -rp "? Infrastructure repository (owner/repo) [$infra_repo]: " in_repo || exit 1
    [[ -z $in_repo ]] || infra_repo="${in_repo#https://github.com/}"
    infra_repo="${infra_repo%.git}"

    read -rp "? GitHub username${gh_user:+ [$gh_user]}: " in_user || exit 1
    [[ -z $in_user ]] || gh_user="$in_user"

    read -rsp "? GitHub Personal Access Token (PAT): " in_token || exit 1
    printf '\n'
    [[ -n $in_token ]] && gh_token="$in_token"
    [[ -n $gh_token ]] || {
      printf '\033[1;31m[ERROR]\033[0m Personal Access Token is required to access a private repository.\n' >&2
      exit 1
    }
  done

  mkdir -p "$tmp_dir/extracted"
  tar -xzf "$tmp_tar" --strip-components=1 -C "$tmp_dir/extracted"

  local extracted_kit=""
  if [[ -f "$tmp_dir/extracted/install.sh" && -f "$tmp_dir/extracted/compose.yaml" ]]; then
    extracted_kit="$tmp_dir/extracted"
  else
    local found_compose
    found_compose="$(find "$tmp_dir/extracted" -maxdepth 3 -name 'compose.yaml' | head -n1)"
    [[ -n $found_compose ]] && extracted_kit="$(dirname "$found_compose")"
  fi

  [[ -n $extracted_kit && -f "$extracted_kit/install.sh" && -f "$extracted_kit/lib/ui.sh" ]] || {
    printf '\033[1;31m[ERROR]\033[0m Downloaded archive from %s does not contain a valid deployment kit.\n' "$infra_repo" >&2
    exit 1
  }

  # Install/refresh kit files on disk while preserving any existing .env, backups, or CREDENTIALS.txt
  if [[ $EUID -ne 0 ]]; then
    sudo mkdir -p "$target_base"
    sudo cp -a "$extracted_kit/." "$target_base/"
    sudo chmod +x "$target_base/install.sh"
    [[ ! -f "$target_base/uninstall.sh" ]] || sudo chmod +x "$target_base/uninstall.sh"
    # Reuse the entered PAT for ghcr.io so the operator is not prompted twice
    if [[ -n $gh_user && -n $gh_token ]] && command -v docker >/dev/null 2>&1; then
      printf '%s' "$gh_token" | sudo docker login ghcr.io -u "$gh_user" --password-stdin >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp_dir"
    trap - RETURN
    printf '\033[1;32m[SUCCESS]\033[0m Deployment kit ready in %s\n\n' "$target_base"
    exec sudo bash "$target_base/install.sh" "$@" </dev/tty
  else
    mkdir -p "$target_base"
    cp -a "$extracted_kit/." "$target_base/"
    chmod +x "$target_base/install.sh"
    [[ ! -f "$target_base/uninstall.sh" ]] || chmod +x "$target_base/uninstall.sh"
    if [[ -n $gh_user && -n $gh_token ]] && command -v docker >/dev/null 2>&1; then
      printf '%s' "$gh_token" | docker login ghcr.io -u "$gh_user" --password-stdin >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp_dir"
    trap - RETURN
    printf '\033[1;32m[SUCCESS]\033[0m Deployment kit ready in %s\n\n' "$target_base"
    exec bash "$target_base/install.sh" "$@" </dev/tty
  fi
}

KIT_DIR=""
_self_bootstrap "$@"
if [[ $EUID -ne 0 ]]; then exec sudo bash "$KIT_DIR/install.sh" "$@"; fi
# shellcheck source=lib/ui.sh
source "$KIT_DIR/lib/ui.sh"

# Exported shell variables would override .env inside Compose
unset COMPOSE_PROJECT_NAME COMPOSE_FILE EDUINNOVATE_IMAGE TRAEFIK_IMAGE DOMAIN SITE_NAME ACME_EMAIL DB_ROOT_PASSWORD ADMIN_PASSWORD

DEFAULT_IMAGE_REPO='ghcr.io/sanjkoshi/eduinnovate'
IMAGE_REPO="$DEFAULT_IMAGE_REPO"
ENV_FILE="$KIT_DIR/.env"
PROPS_FILE="$KIT_DIR/deploy.properties"
LOG="$KIT_DIR/install.log"
APP_SERVICES=(backend websocket frontend queue-long queue-short scheduler)

# Defaults (TAG is resolved dynamically from ghcr.io / local cache—never hardcoded)
DEFAULT_DB_PASSWORD='123'
DEFAULT_ADMIN_PASSWORD='admin'
DEFAULT_PROJECT='eduinnovate'
DEFAULT_DOMAIN='test.inovschool.com'
DEFAULT_EMAIL='sanj.koshi@gmail.com'
DEFAULT_TRAEFIK='traefik:v3.6'

# Runtime state
DB_ROOT_PASSWORD='' ADMIN_PASSWORD='' NEW_ADMIN_PASSWORD='' PROJECT='' ACTIVE_ENV='' TMP_ENV=''
TEMP_DB_CONTAINER=''
DELETE_PROPS_AFTER=1
KEEP_PROPS=0
STAGE=0
ids=()
AVAILABLE_TAGS=()
LATEST_TAG=''
RECOMMENDED_TAG=''

# CLI override variables (empty = not explicitly set via CLI)
CLI_MODE=''
CLI_REPO=''
CLI_TAG=''
CLI_PROJECT=''
CLI_DOMAIN=''
CLI_SITE=''
CLI_EMAIL=''
CLI_MYSQL_PW=''
CLI_ADMIN_PW=''
CLI_ENV_FILE=''
CLI_PROPS_FILE=''
CLI_REDEPLOY=''
CLI_RECREATE=''
CLI_AUTO_RESET_DB=''
CLI_YES=0
CLI_PROMPTS=0

usage() {
  cat <<'EOF'
Usage: bash install.sh [OPTIONS]

Modes:
  --mode default            Run unattended using latest GHCR tag / deploy.properties / .env
  --mode manual             Fetch GHCR tags, generate deploy.properties, review/select, and deploy
  --mode edit               Open deploy.properties in editor before deploying
  --mode redeploy           Unattended update/redeploy of an existing deployment
  --mode new                Unattended new individual deployment (mode 1)
  --mode separate           Unattended new separate deployment (mode 2)
  --prompts                 Use classic step-by-step interactive prompts

Deployment Options:
  --repo <image_repo>       Container repository (default: ghcr.io/sanjkoshi/eduinnovate)
  --tag <tag>               Image tag to deploy (default: auto-detected latest from GHCR)
  --project <name>          Compose project name (default: eduinnovate)
  --domain <domain>         Public domain (default: test.inovschool.com)
  --site <site>             Frappe site name (default: same as --domain)
  --email <email>           Email for Let's Encrypt TLS certificates
  --mysql-password <pass>   MariaDB root password (default: 123)
  --admin-password <pass>   Frappe Administrator password, min 4 chars (default: admin)
  --env-file <path>         Path to a previous .env file
  --properties <path>       Path to custom deploy.properties file

Automation & Recovery Flags:
  --redeploy                Force redeploy even if the same tag is already running
  --recreate-broken         Automatically recreate site database if site is broken
  --no-auto-reset-db        Disable automatic MariaDB root password reset on mismatch
  --keep-properties         Keep deploy.properties after completion (deleted by default)
  -y, --yes                 Auto-confirm prompts
  -h, --help                Show this help message

Examples:
  bash install.sh --mode manual
  bash install.sh --mode default
  bash install.sh --mode redeploy --mysql-password 123 --admin-password admin
  bash install.sh --mode redeploy --tag 0.0.2
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --mode)            [[ $# -ge 2 ]] || die '--mode requires a value'; CLI_MODE=$2; shift 2 ;;
      --mode=*)          CLI_MODE=${1#*=}; shift ;;
      --repo)            [[ $# -ge 2 ]] || die '--repo requires a value'; CLI_REPO=$2; shift 2 ;;
      --repo=*)          CLI_REPO=${1#*=}; shift ;;
      --tag)             [[ $# -ge 2 ]] || die '--tag requires a value'; CLI_TAG=$2; shift 2 ;;
      --tag=*)           CLI_TAG=${1#*=}; shift ;;
      --project)         [[ $# -ge 2 ]] || die '--project requires a value'; CLI_PROJECT=$2; shift 2 ;;
      --project=*)       CLI_PROJECT=${1#*=}; shift ;;
      --domain)          [[ $# -ge 2 ]] || die '--domain requires a value'; CLI_DOMAIN=$2; shift 2 ;;
      --domain=*)        CLI_DOMAIN=${1#*=}; shift ;;
      --site)            [[ $# -ge 2 ]] || die '--site requires a value'; CLI_SITE=$2; shift 2 ;;
      --site=*)          CLI_SITE=${1#*=}; shift ;;
      --email)           [[ $# -ge 2 ]] || die '--email requires a value'; CLI_EMAIL=$2; shift 2 ;;
      --email=*)         CLI_EMAIL=${1#*=}; shift ;;
      --mysql-password|--db-password)
                         [[ $# -ge 2 ]] || die "$1 requires a value"; CLI_MYSQL_PW=$2; shift 2 ;;
      --mysql-password=*|--db-password=*)
                         CLI_MYSQL_PW=${1#*=}; shift ;;
      --admin-password)  [[ $# -ge 2 ]] || die '--admin-password requires a value'; CLI_ADMIN_PW=$2; shift 2 ;;
      --admin-password=*) CLI_ADMIN_PW=${1#*=}; shift ;;
      --env-file|--previous-env)
                         [[ $# -ge 2 ]] || die "$1 requires a path"; CLI_ENV_FILE=$2; shift 2 ;;
      --env-file=*|--previous-env=*)
                         CLI_ENV_FILE=${1#*=}; shift ;;
      --properties)      [[ $# -ge 2 ]] || die '--properties requires a path'; CLI_PROPS_FILE=$2; shift 2 ;;
      --properties=*)    CLI_PROPS_FILE=${1#*=}; shift ;;
      --redeploy|--force-redeploy)
                         CLI_REDEPLOY='true'; shift ;;
      --recreate-broken) CLI_RECREATE='true'; shift ;;
      --no-auto-reset-db) CLI_AUTO_RESET_DB='false'; shift ;;
      --keep-properties) KEEP_PROPS=1; shift ;;
      --prompts|--interactive)
                         CLI_PROMPTS=1; shift ;;
      -y|--yes)          CLI_YES=1; shift ;;
      -h|--help)         usage; exit 0 ;;
      *)                 die "Unknown option: $1 (use --help for usage)" ;;
    esac
  done
}

parse_args "$@"
[[ -z $CLI_PROPS_FILE ]] || PROPS_FILE=$CLI_PROPS_FILE

umask 077
: >>"$LOG"; chmod 600 "$LOG"

cleanup() {
  [[ -z $TMP_ENV ]] || rm -f "$TMP_ENV"
  if [[ -n $TEMP_DB_CONTAINER ]]; then
    docker rm -f "$TEMP_DB_CONTAINER" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT
trap 'error "Stopped at line $LINENO. No data volumes were removed. Full log: $LOG"' ERR

stage() { STAGE=$((STAGE + 1)); section "[$STAGE/7] $*"; }
dc() { docker compose --project-directory "$KIT_DIR" -p "$PROJECT" --env-file "$ACTIVE_ENV" -f "$KIT_DIR/compose.yaml" "$@"; }
app() { dc run --rm --no-deps -T backend "$@"; }

is_true() {
  [[ ${1,,} =~ ^(1|true|yes|y|on)$ ]]
}

# Compare two semantic version tags: returns 0 if $1 > $2, 1 otherwise
version_gt() {
  local a=${1#v} b=${2#v}
  [[ $a != "$b" ]] || return 1
  [[ $(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -n1) == "$a" ]]
}

# Redact secrets without corrupting common words like "Administrator" or "mysqladmin" when defaults like "admin"/"123" are used
redact() {
  local line s
  while IFS= read -r line || [[ -n $line ]]; do
    for s in "$DB_ROOT_PASSWORD" "$ADMIN_PASSWORD" "$NEW_ADMIN_PASSWORD"; do
      [[ -z $s ]] && continue
      if ((${#s} >= 6)); then
        line=${line//"$s"/********}
      else
        line=$(printf '%s' "$line" | sed -E \
          -e "s/((PASSWORD|DBPW|ADMINPW|MYSQL_PWD)[=:'\"[:space:]]+)${s}/\1********/g" \
          -e "s/(--(db-root-password|admin-password)[=[:space:]]+)${s}/\1********/g" \
          -e "s/(IDENTIFIED BY ')${s}(')/\1********\2/g")
      fi
    done
    printf '%s\n' "$line"
  done
}

# step "Description" command...  -> streams live child logs & dumps full error log on failure
step() {
  local msg=$1 rc=0 start_line
  shift
  info "$msg..."
  printf '\n### %s\n' "$msg" >>"$LOG"
  start_line=$(wc -l <"$LOG")

  (
    "$@" </dev/null 2>&1 | redact | while IFS= read -r line || [[ -n $line ]]; do
      printf '%s\n' "$line" >>"$LOG"
      printf '  %s│%s %s\n' "$D" "$N" "$line"
    done
  ) || rc=$?

  if ((rc)); then
    error "$msg failed (exit code $rc). Complete error output:"
    printf '%s──────────────────────────────────────────────────────────────%s\n' "$R" "$N" >&2
    tail -n +"$((start_line + 1))" "$LOG" >&2
    printf '%s──────────────────────────────────────────────────────────────%s\n' "$R" "$N" >&2
    return "$rc"
  fi
  success "$msg"
}

# step_progress EST_SECONDS "Description" command...
# Streams live child logs AND renders a 1%..100% progress bar with ETA in seconds left
step_progress() {
  local est_sec=$1 msg=$2 rc=0
  shift 2
  info "$msg..."
  printf '\n### %s\n' "$msg" >>"$LOG"

  local step_out pid start_ts now elapsed pct=1 next_line=1 phase="$msg"
  step_out=$(mktemp "$KIT_DIR/.step.out.XXXXXX")

  ( "$@" </dev/null 2>&1 | redact >"$step_out" ) &
  pid=$!
  start_ts=$(date +%s)
  local last_printed_pct=-10

  while kill -0 "$pid" 2>/dev/null; do
    now=$(date +%s)
    elapsed=$((now - start_ts))

    # Stream any newly produced lines from the child process
    local total_lines
    total_lines=$(wc -l <"$step_out" 2>/dev/null || echo 0)
    if ((total_lines >= next_line)); then
      if [[ -t 1 ]]; then
        printf '\r\e[K'
      fi
      while IFS= read -r line || [[ -n $line ]]; do
        printf '%s\n' "$line" >>"$LOG"
        printf '  %s│%s %s\n' "$D" "$N" "$line"

        # Milestone detection for Frappe bench / Docker phases
        case "$line" in
          *"Creating Database"*)                ((pct < 15)) && pct=15; phase='Creating database' ;;
          *"Installing frappe"*)                ((pct < 30)) && pct=30; phase='Installing Frappe framework' ;;
          *"Updating DocTypes for frappe"*)     ((pct < 52)) && pct=52; phase='Updating Frappe DocTypes' ;;
          *"Installing eduinnovate"*)           ((pct < 68)) && pct=68; phase='Installing Eduinnovate app' ;;
          *"Updating DocTypes for eduinnovate"*)((pct < 84)) && pct=84; phase='Updating Eduinnovate DocTypes' ;;
          *"Updating Dashboard"*|*"Administrator"*) ((pct < 93)) && pct=93; phase='Finalizing site setup' ;;
          *"Scheduler is disabled"*)            ((pct < 97)) && pct=97; phase='Wrapping up' ;;
          *"Migrating "*)                       ((pct < 25)) && pct=25; phase='Running database migrations' ;;
          *"Executing "*)                       ((pct < 60)) && pct=60; phase='Executing patches' ;;
          *"Updating DocTypes"*)                ((pct < 80)) && pct=80; phase='Syncing DocTypes' ;;
          *"Rebuilding"*)                       ((pct < 92)) && pct=92; phase='Rebuilding search/assets' ;;
          *"Backing up"*)                       ((pct < 50)) && pct=50; phase='Dumping database & files' ;;
        esac
      done < <(sed -n "${next_line},${total_lines}p" "$step_out")
      next_line=$((total_lines + 1))
    fi

    # Smooth time-based progress interpolation (never hits 100% until command exits 0)
    if ((est_sec > 0)); then
      local time_pct=$(( (elapsed * 95) / est_sec ))
      ((time_pct > 96)) && time_pct=96
      ((time_pct > pct)) && pct=$time_pct
    fi
    ((pct < 1)) && pct=1

    if [[ -t 1 ]]; then
      printf '\r\e[K'
      render_bar "$pct" "$elapsed" "$est_sec" "$phase"
    elif ((pct - last_printed_pct >= 15)); then
      local rem=$((est_sec - elapsed)); ((rem < 1)) && rem=1
      info "Progress: ${pct}% | ETA: ~${rem}s left ($phase)"
      last_printed_pct=$pct
    fi
    sleep 0.4
  done

  wait "$pid" || rc=$?
  now=$(date +%s)
  elapsed=$((now - start_ts))

  # Flush any final lines written right before process exit
  local final_lines
  final_lines=$(wc -l <"$step_out" 2>/dev/null || echo 0)
  if ((final_lines >= next_line)); then
    [[ -t 1 ]] && printf '\r\e[K'
    while IFS= read -r line || [[ -n $line ]]; do
      printf '%s\n' "$line" >>"$LOG"
      printf '  %s│%s %s\n' "$D" "$N" "$line"
    done < <(sed -n "${next_line},${final_lines}p" "$step_out")
  fi

  if ((rc)); then
    [[ -t 1 ]] && printf '\r\e[K'
    error "$msg failed (exit code $rc). Complete error output:"
    printf '%s──────────────────────────────────────────────────────────────%s\n' "$R" "$N" >&2
    cat "$step_out" >&2
    printf '%s──────────────────────────────────────────────────────────────%s\n' "$R" "$N" >&2
    rm -f "$step_out"
    return "$rc"
  fi

  if [[ -t 1 ]]; then
    printf '\r\e[K'
    render_bar 100 "$elapsed" "$elapsed" "Completed in ${elapsed}s"
    printf '\n'
  fi
  rm -f "$step_out"
  success "$msg (${elapsed}s)"
}

# Verify that Docker has valid, working credentials for the target GHCR repository
ghcr_verify_access() {
  local repo_path="${IMAGE_REPO#ghcr.io/}"
  local cfg="${DOCKER_CONFIG:-/root/.docker}/config.json"
  [[ -f $cfg ]] || return 1

  if command -v python3 >/dev/null 2>&1; then
    python3 - "$repo_path" "$cfg" <<'PY' >/dev/null 2>&1
import base64, json, os, re, subprocess, sys, urllib.error, urllib.parse, urllib.request

repo, cfg_file = sys.argv[1], sys.argv[2]
try:
    with open(cfg_file, "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    sys.exit(1)

basic_auth = None
auths = data.get("auths") or {}
for key in ("ghcr.io", "https://ghcr.io", "https://ghcr.io/v1/", "https://ghcr.io/v2/"):
    entry = auths.get(key)
    if isinstance(entry, dict):
        if entry.get("auth"):
            basic_auth = "Basic " + entry["auth"].strip()
            break
        if entry.get("username") and entry.get("password"):
            raw = f"{entry['username']}:{entry['password']}".encode("utf-8")
            basic_auth = "Basic " + base64.b64encode(raw).decode("ascii")
            break

if not basic_auth:
    helper = (data.get("credHelpers") or {}).get("ghcr.io") or data.get("credsStore")
    if helper:
        try:
            proc = subprocess.run([f"docker-credential-{helper}", "get"], input="ghcr.io\n", text=True, capture_output=True, timeout=5)
            if proc.returncode == 0:
                creds = json.loads(proc.stdout)
                u, p = creds.get("Username", ""), creds.get("Secret", "")
                if u and p:
                    basic_auth = "Basic " + base64.b64encode(f"{u}:{p}".encode("utf-8")).decode("ascii")
        except Exception:
            pass

if not basic_auth:
    sys.exit(1)

token_url = f"https://ghcr.io/token?{urllib.parse.urlencode({'service': 'ghcr.io', 'scope': f'repository:{repo}:pull'})}"
try:
    req = urllib.request.Request(token_url, headers={"Accept": "application/json", "Authorization": basic_auth})
    with urllib.request.urlopen(req, timeout=8) as resp:
        body = json.loads(resp.read().decode("utf-8"))
        tok = body.get("token") or body.get("access_token")
        if not tok:
            sys.exit(1)
        # Verify the bearer token can actually list tags for this repository
        t_req = urllib.request.Request(
            f"https://ghcr.io/v2/{repo}/tags/list?n=1",
            headers={"Accept": "application/json", "Authorization": f"Bearer {tok}"}
        )
        with urllib.request.urlopen(t_req, timeout=8) as t_resp:
            sys.exit(0 if t_resp.status == 200 else 1)
except Exception:
    sys.exit(1)
PY
    return $?
  fi
  grep -q '"ghcr.io"' "$cfg"
}

prompt_ghcr_credentials() {
  local in_repo in_user in_token
  printf '\n%sInfrastructure / Registry Access Required%s\n' "$B" "$N"
  read -rp "${C}?${N} Container repository path [${IMAGE_REPO}]: " in_repo || die 'Input closed.'
  [[ -z $in_repo ]] || IMAGE_REPO="$in_repo"

  read -rp "${C}?${N} GitHub / GHCR username: " in_user || die 'Input closed.'
  [[ -n $in_user ]] || die 'Username is required.'

  read -rsp "${C}?${N} GitHub Personal Access Token (PAT with read:packages): " in_token || die 'Input closed.'
  echo
  [[ -n $in_token ]] || die 'Personal Access Token is required.'

  printf '%s' "$in_token" | docker login ghcr.io -u "$in_user" --password-stdin >/dev/null \
    || die 'GHCR login failed. Check your username and token.'
}

# Dynamically query ghcr.io/v2/<repo>/tags/list (and merge locally cached tags as offline fallback).
# Outputs sorted tags (newest version first), one per line.
query_ghcr_tags() {
  local repo_path="${IMAGE_REPO#ghcr.io/}"
  local cfg="${DOCKER_CONFIG:-/root/.docker}/config.json"
  local extra_tags="${1:-}"

  if command -v python3 >/dev/null 2>&1; then
    python3 - "$repo_path" "$cfg" "$extra_tags" <<'PY'
import base64
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

repo = sys.argv[1]
cfg_path = sys.argv[2]
extra_raw = sys.argv[3] if len(sys.argv) > 3 else ""

def get_basic_auth(cfg_file):
    if not os.path.isfile(cfg_file):
        return None
    try:
        with open(cfg_file, "r", encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        return None

    auths = data.get("auths") or {}
    for key in ("ghcr.io", "https://ghcr.io", "https://ghcr.io/v1/", "https://ghcr.io/v2/"):
        entry = auths.get(key)
        if isinstance(entry, dict):
            if entry.get("auth"):
                return "Basic " + entry["auth"].strip()
            if entry.get("username") and entry.get("password"):
                raw = f"{entry['username']}:{entry['password']}".encode("utf-8")
                return "Basic " + base64.b64encode(raw).decode("ascii")

    helper = (data.get("credHelpers") or {}).get("ghcr.io") or data.get("credsStore")
    if helper:
        try:
            proc = subprocess.run(
                [f"docker-credential-{helper}", "get"],
                input="ghcr.io\n",
                text=True,
                capture_output=True,
                timeout=5,
            )
            if proc.returncode == 0:
                creds = json.loads(proc.stdout)
                u, p = creds.get("Username", ""), creds.get("Secret", "")
                if u and p:
                    raw = f"{u}:{p}".encode("utf-8")
                    return "Basic " + base64.b64encode(raw).decode("ascii")
        except Exception:
            pass
    return None

def parse_www_auth(www_auth):
    realm = "https://ghcr.io/token"
    service = "ghcr.io"
    scope = f"repository:{repo}:pull"
    if not www_auth:
        return realm, service, scope
    m_realm = re.search(r'realm="([^"]+)"', www_auth)
    m_service = re.search(r'service="([^"]+)"', www_auth)
    m_scope = re.search(r'scope="([^"]+)"', www_auth)
    if m_realm:
        realm = m_realm.group(1)
    if m_service:
        service = m_service.group(1)
    if m_scope:
        scope = m_scope.group(1)
    return realm, service, scope

def fetch_remote_tags():
    list_url = f"https://ghcr.io/v2/{repo}/tags/list?n=100"
    basic_auth = get_basic_auth(cfg_path)
    bearer_token = None

    req = urllib.request.Request(list_url, headers={"Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=8) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            return data.get("tags") or []
    except urllib.error.HTTPError as e:
        if e.code != 401:
            return []
        www_auth = e.headers.get("WWW-Authenticate", "")
    except Exception:
        return []

    realm, service, scope = parse_www_auth(www_auth)
    token_url = f"{realm}?{urllib.parse.urlencode({'service': service, 'scope': scope})}"
    t_headers = {"Accept": "application/json"}
    if basic_auth:
        t_headers["Authorization"] = basic_auth

    try:
        t_req = urllib.request.Request(token_url, headers=t_headers)
        with urllib.request.urlopen(t_req, timeout=8) as t_resp:
            t_data = json.loads(t_resp.read().decode("utf-8"))
            bearer_token = t_data.get("token") or t_data.get("access_token")
    except Exception:
        return []

    if not bearer_token:
        return []

    tags = []
    next_url = list_url
    for _ in range(10):
        l_req = urllib.request.Request(
            next_url,
            headers={
                "Accept": "application/json",
                "Authorization": f"Bearer {bearer_token}",
            },
        )
        try:
            with urllib.request.urlopen(l_req, timeout=8) as l_resp:
                body = json.loads(l_resp.read().decode("utf-8"))
                tags.extend(body.get("tags") or [])
                link = l_resp.headers.get("Link", "")
                m_next = re.search(r'<([^>]+)>;\s*rel="next"', link)
                if m_next:
                    nxt = m_next.group(1)
                    next_url = nxt if nxt.startswith("http") else f"https://ghcr.io{nxt}"
                else:
                    break
        except Exception:
            break
    return tags

def version_key(tag):
    clean = tag.lstrip("vV")
    if clean.lower() == "latest":
        return (0, ())
    parts = re.split(r"[._-]+", clean)
    if all(p.isdigit() for p in parts if p != ""):
        return (2, tuple(int(p) for p in parts if p != ""))
    norm = []
    for p in parts:
        if p.isdigit():
            norm.append((1, int(p), ""))
        else:
            norm.append((0, 0, p))
    return (1, tuple(norm))

all_tags = set(fetch_remote_tags())
for item in extra_raw.splitlines():
    t = item.strip()
    if t and t != "<none>":
        all_tags.add(t)

filtered = [
    t for t in all_tags
    if t and not t.endswith((".sig", ".att", ".sbom")) and not t.startswith("sha256-")
]
for t in sorted(filtered, key=version_key, reverse=True):
    print(t)
PY
    return 0
  fi

  # Pure shell fallback if python3 is unavailable
  printf '%s\n' "$extra_tags" | awk 'NF && $1 != "<none>"' | sort -Vr -u
}

discover_repository_tags() {
  local local_tags combined_extra
  local_tags=$(docker images "$IMAGE_REPO" --format '{{.Tag}}' 2>/dev/null || true)
  combined_extra=$(printf '%s\n%s\n' "$local_tags" "${OLD_TAG:-}")

  info "Fetching available versions from $IMAGE_REPO..."
  mapfile -t AVAILABLE_TAGS < <(query_ghcr_tags "$combined_extra")
  printf 'Discovered tags for %s: %s\n' "$IMAGE_REPO" "${AVAILABLE_TAGS[*]:-none}" >>"$LOG"

  if ((${#AVAILABLE_TAGS[@]} > 0)); then
    LATEST_TAG=${AVAILABLE_TAGS[0]}
    # Prefer the highest concrete version tag over literal 'latest' if both exist
    if [[ ${LATEST_TAG,,} == latest && ${#AVAILABLE_TAGS[@]} -gt 1 ]]; then
      LATEST_TAG=${AVAILABLE_TAGS[1]}
    fi
  else
    LATEST_TAG=${OLD_TAG:-}
  fi
}

show_available_tags() {
  local current_tag=${1:-}
  ((${#AVAILABLE_TAGS[@]} > 0)) || return 0

  printf '\n%sAvailable versions in %s:%s\n' "$B" "$IMAGE_REPO" "$N"
  local idx=1 t badges=()
  for t in "${AVAILABLE_TAGS[@]}"; do
    badges=()
    [[ $t == "$LATEST_TAG" ]]  && badges+=("${G}latest${N}")
    [[ -n $current_tag && $t == "$current_tag" ]] && badges+=("${Y}installed${N}")
    if ((${#badges[@]} > 0)); then
      local joined
      joined=$(IFS=', '; echo "${badges[*]}")
      printf '  %s%2d)%s %-16s [%s]\n' "$C" "$idx" "$N" "$t" "$joined"
    else
      printf '  %s%2d)%s %s\n' "$C" "$idx" "$N" "$t"
    fi
    idx=$((idx + 1))
  done
  printf '\n'
}

# Resolve user input that may be either a 1-based index from AVAILABLE_TAGS or an explicit tag string
resolve_tag_choice() {
  local input=$1
  if [[ $input =~ ^[0-9]+$ ]] && ((input >= 1 && input <= ${#AVAILABLE_TAGS[@]})); then
    printf '%s' "${AVAILABLE_TAGS[$((input - 1))]}"
  else
    printf '%s' "$input"
  fi
}

# step_docker_pull "Description" IMAGE_REF
# Runs `docker pull` directly attached to the terminal so Docker renders native
# parallel per-layer progress bars in place (no line-by-line spam).
step_docker_pull() {
  local msg=$1 image_ref=$2 rc=0 start_ts now elapsed
  info "$msg..."
  printf '\n### %s\n' "$msg" >>"$LOG"
  start_ts=$(date +%s)

  docker pull "$image_ref" || rc=$?

  now=$(date +%s)
  elapsed=$((now - start_ts))
  if ((rc)); then
    printf 'docker pull %s failed with exit code %d after %ds\n' "$image_ref" "$rc" "$elapsed" >>"$LOG"
    error "$msg failed (exit code $rc)."
    return "$rc"
  fi
  printf 'docker pull %s succeeded in %ds (id=%s)\n' "$image_ref" "$elapsed" \
    "$(docker image inspect -f '{{.Id}}' "$image_ref" 2>/dev/null || echo unknown)" >>"$LOG"
  success "$msg (${elapsed}s)"
}

# step_compose_pull "Description" SERVICE...
# Runs `docker compose pull` directly attached to the terminal so Docker Compose
# renders native live updating progress bars for Redis, MariaDB, and Traefik
# instead of flooding the terminal with repeated `Downloading X.XXXMB` lines.
step_compose_pull() {
  local msg=$1 rc=0 start_ts now elapsed
  shift
  info "$msg..."
  printf '\n### %s\n' "$msg" >>"$LOG"
  start_ts=$(date +%s)

  dc pull "$@" || rc=$?

  now=$(date +%s)
  elapsed=$((now - start_ts))
  if ((rc)); then
    printf 'docker compose pull (%s) failed with exit code %d after %ds\n' "$*" "$rc" "$elapsed" >>"$LOG"
    error "$msg failed (exit code $rc)."
    return "$rc"
  fi
  printf 'docker compose pull (%s) succeeded in %ds\n' "$*" "$elapsed" >>"$LOG"
  success "$msg (${elapsed}s)"
}

valid_password() { [[ -n $1 && $1 != *[\'\\[:space:]]* ]]; }

# new_password VAR "Label" "default_value"
new_password() {
  local p1 p2 def=${3:-}
  while true; do
    if [[ -n $def ]]; then
      read -rsp "${C}?${N} $2 (min 4 chars, blank = '$def'): " p1; echo
    else
      read -rsp "${C}?${N} $2 (min 4 chars, blank = generate): " p1; echo
    fi
    if [[ -z $p1 ]]; then
      if [[ -n $def ]]; then
        p1=$def
        info "Using default $2."
      else
        p1=$(openssl rand -hex 12)
        info "A strong $2 was generated."
      fi
    else
      if ((${#p1} < 4)) || ! valid_password "$p1"; then
        warn "Use 4+ characters without spaces, ' or \\"; continue
      fi
      read -rsp "${C}?${N} Repeat it: " p2; echo
      [[ $p1 == "$p2" ]] || { warn 'Passwords do not match.'; continue; }
    fi
    printf -v "$1" '%s' "$p1"; return
  done
}

write_env() {
  cat >"$1" <<ENV
COMPOSE_PROJECT_NAME='$PROJECT'
EDUINNOVATE_IMAGE='$IMAGE'
TRAEFIK_IMAGE='$TRAEFIK_IMAGE'
DOMAIN='$DOMAIN'
SITE_NAME='$SITE_NAME'
ACME_EMAIL='$ACME_EMAIL'
DB_ROOT_PASSWORD='$DB_ROOT_PASSWORD'
ADMIN_PASSWORD='$ADMIN_PASSWORD'
ENV
  chmod 600 "$1"
}

write_properties() {
  local target=$1
  local tags_comment="none (offline or private registry)"
  if ((${#AVAILABLE_TAGS[@]} > 0)); then
    tags_comment=$(IFS=', '; echo "${AVAILABLE_TAGS[*]}")
  fi
  cat >"$target" <<PROPS
# ==============================================================================
# Eduinnovate Deployment Properties (Key-Value Configuration)
# Edit any value below, save the file, and press Enter in the installer.
# NOTE: This file is automatically deleted once deployment completes.
# ==============================================================================

# Deployment choice: 1 = New individual, 2 = New separate, 3 = Update / redeploy
MODE=$PROP_MODE

# Compose project name & Docker image tag (auto-discovered from $IMAGE_REPO)
# Available tags: $tags_comment
PROJECT=$PROP_PROJECT
TAG=$PROP_TAG
TRAEFIK_IMAGE=$PROP_TRAEFIK_IMAGE

# Public domain, Frappe site name & Let's Encrypt email
DOMAIN=$PROP_DOMAIN
SITE_NAME=$PROP_SITE_NAME
ACME_EMAIL=$PROP_ACME_EMAIL

# Credentials (defaults: MariaDB root = 123, Frappe Admin = admin, min 4 chars)
MYSQL_ROOT_PASSWORD=$PROP_MYSQL_PW
ADMIN_PASSWORD=$PROP_ADMIN_PW
CHANGE_ADMIN_PASSWORD=$PROP_CHANGE_ADMIN_PW

# Automation & recovery flags (true / false)
AUTO_RESET_MYSQL_PASSWORD=$PROP_AUTO_RESET_DB
REDEPLOY_SAME_TAG=$PROP_REDEPLOY
RECREATE_BROKEN_SITE=$PROP_RECREATE

# Optional: path to previous .env or backup folder name for downgrade restore
PREVIOUS_ENV_PATH=$PROP_PREVIOUS_ENV
RESTORE_BACKUP_NAME=$PROP_RESTORE_BACKUP
PROPS
  chmod 600 "$target"
}

load_properties() {
  local file=$1 v
  [[ -f $file ]] || return 0
  v=$(env_get "$file" MODE);                      [[ -z $v ]] || PROP_MODE=$v
  v=$(env_get "$file" PROJECT);                   [[ -z $v ]] || PROP_PROJECT=$v
  v=$(env_get "$file" TAG);                       [[ -z $v ]] || PROP_TAG=$v
  v=$(env_get "$file" TRAEFIK_IMAGE);             [[ -z $v ]] || PROP_TRAEFIK_IMAGE=$v
  v=$(env_get "$file" DOMAIN);                    [[ -z $v ]] || PROP_DOMAIN=$v
  v=$(env_get "$file" SITE_NAME);                 [[ -z $v ]] || PROP_SITE_NAME=$v
  v=$(env_get "$file" ACME_EMAIL);                [[ -z $v ]] || PROP_ACME_EMAIL=$v
  v=$(env_get "$file" MYSQL_ROOT_PASSWORD);       [[ -z $v ]] || PROP_MYSQL_PW=$v
  v=$(env_get "$file" ADMIN_PASSWORD);            [[ -z $v ]] || PROP_ADMIN_PW=$v
  v=$(env_get "$file" CHANGE_ADMIN_PASSWORD);     [[ -z $v ]] || PROP_CHANGE_ADMIN_PW=$v
  v=$(env_get "$file" AUTO_RESET_MYSQL_PASSWORD); [[ -z $v ]] || PROP_AUTO_RESET_DB=$v
  v=$(env_get "$file" REDEPLOY_SAME_TAG);         [[ -z $v ]] || PROP_REDEPLOY=$v
  v=$(env_get "$file" RECREATE_BROKEN_SITE);      [[ -z $v ]] || PROP_RECREATE=$v
  v=$(env_get "$file" PREVIOUS_ENV_PATH);         [[ -z $v ]] || PROP_PREVIOUS_ENV=$v
  v=$(env_get "$file" RESTORE_BACKUP_NAME);       [[ -z $v ]] || PROP_RESTORE_BACKUP=$v
}

show_properties_summary() {
  local tag_note=''
  if [[ -n $OLD_TAG && $PROP_TAG == "$OLD_TAG" ]]; then
    if [[ -n $LATEST_TAG && $OLD_TAG == "$LATEST_TAG" ]]; then
      tag_note=" ${D}(latest & currently installed — will redeploy)${N}"
    else
      tag_note=" ${D}(currently installed — will redeploy)${N}"
    fi
  elif [[ -n $OLD_TAG && -n $LATEST_TAG && $PROP_TAG == "$LATEST_TAG" ]] && version_gt "$PROP_TAG" "$OLD_TAG"; then
    tag_note=" ${G}(upgrade from $OLD_TAG → $PROP_TAG)${N}"
  elif [[ -n $OLD_TAG ]] && version_gt "$OLD_TAG" "$PROP_TAG"; then
    tag_note=" ${Y}(downgrade from $OLD_TAG → $PROP_TAG)${N}"
  elif [[ -n $LATEST_TAG && $PROP_TAG == "$LATEST_TAG" ]]; then
    tag_note=" ${G}(latest available in GHCR)${N}"
  fi

  printf '\n%s┌─ Active Configuration (%s) ─────────────────────────%s\n' "$C" "$(basename "$PROPS_FILE")" "$N"
  printf '  %sMODE%s                      = %s\n' "$B" "$N" "$PROP_MODE"
  printf '  %sPROJECT%s                   = %s\n' "$B" "$N" "$PROP_PROJECT"
  printf '  %sTAG%s                       = %s%s\n' "$B" "$N" "$PROP_TAG" "$tag_note"
  printf '  %sDOMAIN%s                    = %s\n' "$B" "$N" "$PROP_DOMAIN"
  printf '  %sSITE_NAME%s                 = %s\n' "$B" "$N" "$PROP_SITE_NAME"
  printf '  %sACME_EMAIL%s                = %s\n' "$B" "$N" "$PROP_ACME_EMAIL"
  printf '  %sMYSQL_ROOT_PASSWORD%s       = %s\n' "$B" "$N" "$PROP_MYSQL_PW"
  printf '  %sADMIN_PASSWORD%s            = %s\n' "$B" "$N" "$PROP_ADMIN_PW"
  printf '  %sCHANGE_ADMIN_PASSWORD%s     = %s\n' "$B" "$N" "$PROP_CHANGE_ADMIN_PW"
  printf '  %sAUTO_RESET_MYSQL_PASSWORD%s = %s\n' "$B" "$N" "$PROP_AUTO_RESET_DB"
  printf '  %sREDEPLOY_SAME_TAG%s         = %s\n' "$B" "$N" "$PROP_REDEPLOY"
  printf '  %sRECREATE_BROKEN_SITE%s      = %s\n' "$B" "$N" "$PROP_RECREATE"
  [[ -z $PROP_PREVIOUS_ENV ]]   || printf '  %sPREVIOUS_ENV_PATH%s         = %s\n' "$B" "$N" "$PROP_PREVIOUS_ENV"
  [[ -z $PROP_RESTORE_BACKUP ]] || printf '  %sRESTORE_BACKUP_NAME%s       = %s\n' "$B" "$N" "$PROP_RESTORE_BACKUP"
  printf '%s└──────────────────────────────────────────────────────────────%s\n\n' "$C" "$N"
}

# Automatically reset MariaDB root password via temporary --skip-grant-tables container
reset_mariadb_root_password() {
  local target_pw=$1
  local db_cid db_img escaped_pw ready=0 i

  db_cid=$(dc ps -q db | head -n1)
  [[ -n $db_cid ]] || db_cid=$(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT" --filter "label=com.docker.compose.service=db" | head -n1)
  [[ -n $db_cid ]] || die "Cannot find MariaDB container for project '$PROJECT' to reset password."

  db_img=$(docker inspect -f '{{.Config.Image}}' "$db_cid")
  TEMP_DB_CONTAINER="temp-db-reset-${PROJECT}-$$"

  info "Stopping MariaDB container ($db_cid) for password reset..."
  docker stop "$db_cid" >/dev/null

  docker rm -f "$TEMP_DB_CONTAINER" >/dev/null 2>&1 || true
  info "Starting temporary recovery MariaDB container..."
  docker run -d --name "$TEMP_DB_CONTAINER" --volumes-from "$db_cid" "$db_img" \
    --skip-grant-tables --skip-networking >/dev/null

  for i in $(seq 1 30); do
    if docker exec "$TEMP_DB_CONTAINER" mariadb -u root -e "SELECT 1" >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 1
  done
  if ((ready == 0)); then
    docker rm -f "$TEMP_DB_CONTAINER" >/dev/null 2>&1 || true
    TEMP_DB_CONTAINER=''
    docker start "$db_cid" >/dev/null 2>&1 || true
    die "Temporary recovery MariaDB container did not start in time."
  fi

  # Escape single quotes for SQL literal
  escaped_pw=${target_pw//\'/\'\'}
  info "Updating MariaDB root credentials for localhost and %..."
  docker exec -i "$TEMP_DB_CONTAINER" mariadb -u root <<EOF >/dev/null
FLUSH PRIVILEGES;
CREATE USER IF NOT EXISTS 'root'@'localhost' IDENTIFIED BY '${escaped_pw}';
CREATE USER IF NOT EXISTS 'root'@'%' IDENTIFIED BY '${escaped_pw}';
ALTER USER 'root'@'localhost' IDENTIFIED BY '${escaped_pw}';
ALTER USER 'root'@'%' IDENTIFIED BY '${escaped_pw}';
GRANT ALL PRIVILEGES ON *.* TO 'root'@'localhost' WITH GRANT OPTION;
GRANT ALL PRIVILEGES ON *.* TO 'root'@'%' WITH GRANT OPTION;
FLUSH PRIVILEGES;
EOF

  docker rm -f "$TEMP_DB_CONTAINER" >/dev/null 2>&1 || true
  TEMP_DB_CONTAINER=''

  info "Restarting MariaDB container..."
  docker start "$db_cid" >/dev/null
  for i in $(seq 1 30); do
    if MYSQL_PWD=$target_pw dc exec -T -e MYSQL_PWD db mariadb -uroot -e 'SELECT 1' >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

site_state() {  # prints: absent | ok | broken
  # shellcheck disable=SC2016
  app bash -c 'if [ ! -d "sites/$1" ]; then echo STATE=absent
    elif [ -f "sites/$1/site_config.json" ] && bench --site "$1" list-apps >/dev/null 2>&1; then echo STATE=ok
    else echo STATE=broken; fi' _ "$SITE_NAME" 2>>"$LOG" | sed -n 's/^STATE=//p'
}

backup_site() {
  local dir=$1
  mkdir -p "$dir"; chmod 700 "$KIT_DIR/backups"; chown 1000:1000 "$dir"
  dc run --rm --no-deps -T -v "$dir:/backup" backend \
    bench --site "$SITE_NAME" backup --with-files --backup-path /backup
}

restore_site() {
  local db pub priv
  db=$(find "$RESTORE_DIR" -maxdepth 1 -name '*-database*.sql.gz' -printf '%f\n' | sort | tail -n1)
  pub=$(find "$RESTORE_DIR" -maxdepth 1 -name '*-files.tar' ! -name '*-private-files.tar' -printf '%f\n' | sort | tail -n1)
  priv=$(find "$RESTORE_DIR" -maxdepth 1 -name '*-private-files.tar' -printf '%f\n' | sort | tail -n1)
  [[ -n $db ]] || die "No database dump found in $RESTORE_DIR"
  local args=(--db-root-username root --force "/backup/$db")
  [[ -z $pub ]] || args+=(--with-public-files "/backup/$pub")
  [[ -z $priv ]] || args+=(--with-private-files "/backup/$priv")
  # shellcheck disable=SC2016
  DBPW=$DB_ROOT_PASSWORD dc run --rm --no-deps -T -e DBPW -v "$RESTORE_DIR:/backup:ro" backend \
    bash -c 'site=$1; shift; bench --site "$site" restore --db-root-password "$DBPW" "$@"' _ "$SITE_NAME" "${args[@]}"
}

create_site() {  # $1 = --force to replace a broken site
  # shellcheck disable=SC2016
  DBPW=$DB_ROOT_PASSWORD ADMINPW=$ADMIN_PASSWORD dc exec -T -e DBPW -e ADMINPW backend bash -c '
    if bench new-site --help | grep -q -- --mariadb-user-host-login-scope; then
      scope="--mariadb-user-host-login-scope=%"
    else
      scope="--no-mariadb-socket"
    fi
    bench new-site "$1" ${2:+"$2"} "$scope" --db-root-username root \
      --db-root-password "$DBPW" --admin-password "$ADMINPW" --install-app eduinnovate' _ "$SITE_NAME" "${1:-}"
}

sync_assets() {
  # shellcheck disable=SC2016
  docker run --rm -v "${PROJECT}_sites:/mnt/sites" --entrypoint bash "$IMAGE" -c '
    src=/home/frappe/frappe-bench/sites/assets
    if [ -d "$src" ] && [ ! -L "$src" ] && [ -f "$src/assets.json" ]; then
      rm -rf /mnt/sites/assets && cp -a "$src" /mnt/sites/assets
    fi'
}

check_site_http() {
  local _
  for _ in $(seq 1 40); do
    dc exec -T backend curl -fsS -H "Host: $SITE_NAME" http://frontend:8080/api/method/ping && return 0
    sleep 3
  done
  return 1
}

# ───────────────────────────── 1. checks ─────────────────────────────
banner 'Deployment Installer'
stage 'Checking requirements'
for c in docker openssl flock; do command -v "$c" >/dev/null || die "Missing command: $c"; done
docker info >/dev/null 2>&1 || die 'Docker daemon is not running.'
docker compose version >/dev/null 2>&1 || die 'The Docker Compose plugin is required.'
exec 9>"$KIT_DIR/.lock"; flock -n 9 || die 'Another installer is already running.'
chmod 644 "$KIT_DIR/mysql-client.cnf"   # must be readable by the frappe user (uid 1000)
success 'Docker and Compose are ready.'

# ───────────────────────────── 2. configuration & dynamic tags ───────
stage 'Deployment configuration & version discovery'

SOURCE_ENV=''
if [[ -n $CLI_ENV_FILE ]]; then
  [[ -f $CLI_ENV_FILE ]] || die "Not found: $CLI_ENV_FILE"
  SOURCE_ENV=$CLI_ENV_FILE
elif [[ -f $ENV_FILE ]]; then
  SOURCE_ENV=$ENV_FILE
fi
old() { [[ -n $SOURCE_ENV ]] && env_get "$SOURCE_ENV" "$1" || true; }

# Determine execution mode (automated vs manual properties vs interactive prompts)
AUTO_MODE=0
EDIT_PROPS_NOW=0
FORCED_MODE_NUM=''
case "${CLI_MODE,,}" in
  default|auto|unattended)
    AUTO_MODE=1
    ;;
  redeploy|update|upgrade|3)
    AUTO_MODE=1
    FORCED_MODE_NUM='3'
    ;;
  new|1)
    AUTO_MODE=1
    FORCED_MODE_NUM='1'
    ;;
  separate|2)
    AUTO_MODE=1
    FORCED_MODE_NUM='2'
    ;;
  edit)
    EDIT_PROPS_NOW=1
    ;;
  manual|'')
    # Default interactive mode: discover tags, generate deploy.properties & allow single-step confirm/select
    ;;
  *)
    die "Invalid --mode '$CLI_MODE'. Use: default, manual, edit, redeploy, new, or separate."
    ;;
esac

# Resolve repository path from CLI, properties, or existing .env
OLD_FULL_IMAGE=$(old EDUINNOVATE_IMAGE)
if [[ -n $CLI_REPO ]]; then
  IMAGE_REPO=$CLI_REPO
elif [[ -n $CLI_PROPS_FILE && -f $CLI_PROPS_FILE ]]; then
  _prop_repo=$(env_get "$CLI_PROPS_FILE" IMAGE_REPO)
  [[ -z $_prop_repo ]] || IMAGE_REPO=$_prop_repo
elif [[ -n $OLD_FULL_IMAGE && $OLD_FULL_IMAGE == *:* ]]; then
  IMAGE_REPO=${OLD_FULL_IMAGE%:*}
fi

# Authenticate and verify live access to ghcr.io upfront so we can fetch all repository tags
if ghcr_verify_access; then
  success "Authenticated with $IMAGE_REPO (verified saved credentials)."
else
  warn "No valid credentials found for $IMAGE_REPO (missing, expired, or unauthorized)."
  if ((AUTO_MODE == 0 && CLI_YES == 0)); then
    if confirm 'Enter repository path & GitHub credentials now?'; then
      prompt_ghcr_credentials
      if ghcr_verify_access; then
        success "Authenticated with $IMAGE_REPO."
      else
        warn "Credentials saved, but $IMAGE_REPO could not be queried (will fall back to local cache if available)."
      fi
    fi
  fi
fi

# Detect existing project & currently installed tag on this server/machine
DETECTED_PROJECT=${CLI_PROJECT:-$(old COMPOSE_PROJECT_NAME)}
DETECTED_PROJECT=${DETECTED_PROJECT:-$DEFAULT_PROJECT}
DETECTED_EXISTING=0
docker volume inspect "${DETECTED_PROJECT}_db-data" >/dev/null 2>&1 && DETECTED_EXISTING=1

OLD_CID=$(docker ps -aq --filter "label=com.docker.compose.project=$DETECTED_PROJECT" --filter label=com.docker.compose.service=backend | head -n1)
OLD_ID='' OLD_REF=$(old EDUINNOVATE_IMAGE)
if [[ -n $OLD_CID ]]; then
  OLD_ID=$(docker inspect -f '{{.Image}}' "$OLD_CID")
  [[ -n $OLD_REF ]] || OLD_REF=$(docker inspect -f '{{.Config.Image}}' "$OLD_CID")
fi
OLD_TAG=''; [[ $OLD_REF != *:* ]] || OLD_TAG=${OLD_REF##*:}

# Dynamically discover all available tags from ghcr.io/sanjkoshi/eduinnovate (and local cache)
discover_repository_tags

# Determine smart recommended tag by comparing server's installed version against GHCR tags
RECOMMENDED_TAG=$LATEST_TAG
if [[ $DETECTED_EXISTING == 1 && -n $OLD_TAG ]]; then
  if [[ -z $LATEST_TAG || $OLD_TAG == "$LATEST_TAG" ]]; then
    RECOMMENDED_TAG=$OLD_TAG
    info "Server is already running the latest version ($OLD_TAG). Defaulting to redeploy $OLD_TAG."
  elif version_gt "$LATEST_TAG" "$OLD_TAG"; then
    RECOMMENDED_TAG=$LATEST_TAG
    info "Installed version on server: $OLD_TAG  →  Newer version available: $LATEST_TAG"
  else
    RECOMMENDED_TAG=$OLD_TAG
    info "Installed version on server ($OLD_TAG) is newer than registry tag ($LATEST_TAG). Keeping $OLD_TAG."
  fi
elif [[ -n $LATEST_TAG ]]; then
  info "Fresh deployment detected. Latest available version in GHCR: $LATEST_TAG"
else
  warn "Could not fetch tags from $IMAGE_REPO (offline or not logged in) and no local image was found."
fi

show_available_tags "$OLD_TAG"

# Initialize property defaults dynamically from GHCR + .env / running state
PROP_MODE=${FORCED_MODE_NUM:-$([[ -n $SOURCE_ENV || $DETECTED_EXISTING == 1 ]] && echo 3 || echo 1)}
PROP_PROJECT=$DETECTED_PROJECT
PROP_TAG=$RECOMMENDED_TAG
PROP_TRAEFIK_IMAGE=$(old TRAEFIK_IMAGE); PROP_TRAEFIK_IMAGE=${PROP_TRAEFIK_IMAGE:-$DEFAULT_TRAEFIK}
PROP_DOMAIN=$(old DOMAIN); [[ -n $PROP_DOMAIN ]] || PROP_DOMAIN=$(old SITE_NAME); PROP_DOMAIN=${PROP_DOMAIN:-$DEFAULT_DOMAIN}
PROP_SITE_NAME=$(old SITE_NAME); PROP_SITE_NAME=${PROP_SITE_NAME:-$PROP_DOMAIN}
PROP_ACME_EMAIL=$(old ACME_EMAIL); PROP_ACME_EMAIL=${PROP_ACME_EMAIL:-$DEFAULT_EMAIL}
PROP_MYSQL_PW=$(old DB_ROOT_PASSWORD); PROP_MYSQL_PW=${PROP_MYSQL_PW:-$DEFAULT_DB_PASSWORD}
PROP_ADMIN_PW=$(old ADMIN_PASSWORD); PROP_ADMIN_PW=${PROP_ADMIN_PW:-$DEFAULT_ADMIN_PASSWORD}
PROP_CHANGE_ADMIN_PW='false'
PROP_AUTO_RESET_DB='true'
PROP_REDEPLOY='true'
PROP_RECREATE='false'
PROP_PREVIOUS_ENV=$SOURCE_ENV
PROP_RESTORE_BACKUP=''

# Load any user-supplied properties file if passed via --properties
if [[ -n $CLI_PROPS_FILE && -f $CLI_PROPS_FILE ]]; then
  load_properties "$CLI_PROPS_FILE"
fi

# Apply explicit CLI flags over defaults
[[ -z $FORCED_MODE_NUM ]]   || PROP_MODE=$FORCED_MODE_NUM
[[ -z $CLI_PROJECT ]]       || PROP_PROJECT=$CLI_PROJECT
[[ -z $CLI_TAG ]]           || PROP_TAG=$CLI_TAG
[[ -z $CLI_DOMAIN ]]        || { PROP_DOMAIN=$CLI_DOMAIN; [[ -n $CLI_SITE ]] || PROP_SITE_NAME=$CLI_DOMAIN; }
[[ -z $CLI_SITE ]]          || PROP_SITE_NAME=$CLI_SITE
[[ -z $CLI_EMAIL ]]         || PROP_ACME_EMAIL=$CLI_EMAIL
[[ -z $CLI_MYSQL_PW ]]      || PROP_MYSQL_PW=$CLI_MYSQL_PW
if [[ -n $CLI_ADMIN_PW ]]; then
  PROP_ADMIN_PW=$CLI_ADMIN_PW
  [[ $DETECTED_EXISTING == 0 ]] || PROP_CHANGE_ADMIN_PW='true'
fi
[[ -z $CLI_REDEPLOY ]]      || PROP_REDEPLOY=$CLI_REDEPLOY
[[ -z $CLI_RECREATE ]]      || PROP_RECREATE=$CLI_RECREATE
[[ -z $CLI_AUTO_RESET_DB ]] || PROP_AUTO_RESET_DB=$CLI_AUTO_RESET_DB

# If still no tag (e.g., offline first-time install with no --tag), prompt once if interactive
if [[ -z $PROP_TAG ]]; then
  if ((AUTO_MODE == 0 && CLI_YES == 0)); then
    ask PROP_TAG 'Enter image tag to deploy (e.g. 0.0.2)' ''
    [[ -n $PROP_TAG ]] || die 'No image tag provided.'
  else
    die "Unable to auto-detect image tag from $IMAGE_REPO. Log in with 'docker login ghcr.io' or pass --tag <tag>."
  fi
fi

# Write dynamic deploy.properties in root kit directory
write_properties "$PROPS_FILE"
info "Created dynamic properties file: $PROPS_FILE"

if ((EDIT_PROPS_NOW == 1)); then
  EDITOR_CMD=${EDITOR:-$(command -v nano || command -v vi || echo '')}
  [[ -n $EDITOR_CMD ]] || die 'No terminal editor (nano/vi) found. Edit deploy.properties manually and run with --properties deploy.properties.'
  "$EDITOR_CMD" "$PROPS_FILE"
  load_properties "$PROPS_FILE"
elif ((AUTO_MODE == 0 && CLI_YES == 0 && CLI_PROMPTS == 0)); then
  show_properties_summary
  info "Edit $PROPS_FILE in another terminal if you want to customize any key-value pair."
  if ((${#AVAILABLE_TAGS[@]} > 0)); then
    read -rp "${C}?${N} Press ${B}[Enter]${N} to deploy ${B}$PROP_TAG${N}, enter a version number/tag to switch, or type ${B}e${N} to edit deploy.properties: " PROP_ACTION || die 'Input closed.'
  else
    read -rp "${C}?${N} Press ${B}[Enter]${N} to deploy ${B}$PROP_TAG${N}, or type ${B}e${N} to edit deploy.properties first: " PROP_ACTION || die 'Input closed.'
  fi
  if [[ ${PROP_ACTION,,} == e || ${PROP_ACTION,,} == edit ]]; then
    EDITOR_CMD=${EDITOR:-$(command -v nano || command -v vi || echo '')}
    [[ -n $EDITOR_CMD ]] || die 'No editor found. Edit deploy.properties in another terminal and press Enter.'
    "$EDITOR_CMD" "$PROPS_FILE"
    load_properties "$PROPS_FILE"
  elif [[ -n $PROP_ACTION ]]; then
    PROP_TAG=$(resolve_tag_choice "$PROP_ACTION")
    write_properties "$PROPS_FILE"
    info "Selected version tag: $PROP_TAG"
  fi
elif ((CLI_PROMPTS == 1)); then
  # Classic interactive prompt mode (pre-populated from dynamic GHCR discovery & deploy.properties)
  echo '  1) New individual deployment'
  echo '  2) New separate deployment (team or another person)'
  echo '  3) Update / redeploy an existing deployment'
  ask PROP_MODE 'Choice' "$PROP_MODE"
  if [[ $PROP_MODE == 3 && -z $PROP_PREVIOUS_ENV ]]; then
    ask PROP_PREVIOUS_ENV 'Path to the previous .env (blank if there is none)' ''
  fi
  ask PROP_PROJECT 'Compose project name' "$PROP_PROJECT"
  ask PROP_DOMAIN 'Public domain' "$PROP_DOMAIN"
  ask PROP_SITE_NAME 'Frappe site name' "$PROP_SITE_NAME"
  ask PROP_ACME_EMAIL "Email for Let's Encrypt" "$PROP_ACME_EMAIL"
  show_available_tags "$OLD_TAG"
  ask TAG_INPUT 'Image tag or version number to deploy' "$PROP_TAG"
  PROP_TAG=$(resolve_tag_choice "$TAG_INPUT")
  write_properties "$PROPS_FILE"
else
  info "Running in unattended mode (${CLI_MODE:-default})."
  show_properties_summary
fi

# Re-apply explicit CLI flags so CLI flags always take highest precedence
[[ -z $FORCED_MODE_NUM ]]   || PROP_MODE=$FORCED_MODE_NUM
[[ -z $CLI_PROJECT ]]       || PROP_PROJECT=$CLI_PROJECT
[[ -z $CLI_TAG ]]           || PROP_TAG=$CLI_TAG
[[ -z $CLI_DOMAIN ]]        || PROP_DOMAIN=$CLI_DOMAIN
[[ -z $CLI_SITE ]]          || PROP_SITE_NAME=$CLI_SITE
[[ -z $CLI_EMAIL ]]         || PROP_ACME_EMAIL=$CLI_EMAIL
[[ -z $CLI_MYSQL_PW ]]      || PROP_MYSQL_PW=$CLI_MYSQL_PW
[[ -z $CLI_ADMIN_PW ]]      || PROP_ADMIN_PW=$CLI_ADMIN_PW
[[ -z $CLI_REDEPLOY ]]      || PROP_REDEPLOY=$CLI_REDEPLOY
[[ -z $CLI_RECREATE ]]      || PROP_RECREATE=$CLI_RECREATE
[[ -z $CLI_AUTO_RESET_DB ]] || PROP_AUTO_RESET_DB=$CLI_AUTO_RESET_DB

# Map properties into validated runtime variables
MODE=$PROP_MODE
[[ $MODE =~ ^[123]$ ]] || die "Invalid MODE '$MODE' in deploy.properties (must be 1, 2, or 3)."

if [[ -n $PROP_PREVIOUS_ENV ]]; then
  [[ -f $PROP_PREVIOUS_ENV ]] || die "Previous .env not found: $PROP_PREVIOUS_ENV"
  SOURCE_ENV=$PROP_PREVIOUS_ENV
fi

PROJECT=$PROP_PROJECT
[[ $PROJECT =~ ^[a-z0-9][a-z0-9_-]{1,40}$ ]] || die "Invalid PROJECT '$PROJECT' (use lowercase letters, digits, - or _)."

EXISTING=0
docker volume inspect "${PROJECT}_db-data" >/dev/null 2>&1 && EXISTING=1
if [[ $MODE == 3 && $EXISTING == 0 ]]; then
  if [[ -z $SOURCE_ENV ]]; then
    die "No database volume ${PROJECT}_db-data. Refusing to create an empty one during an update."
  fi
  warn "No database volume exists for '$PROJECT'. Continuing creates a NEW, EMPTY deployment."
  if ((AUTO_MODE == 0 && CLI_YES == 0)); then
    confirm 'Continue?' || die 'Cancelled.'
  fi
fi
if [[ $MODE != 3 && $EXISTING == 1 ]]; then
  die "Project '$PROJECT' already has a database. Choose MODE=3 (or --mode redeploy), or use a different project name."
fi

DOMAIN=$PROP_DOMAIN
[[ $DOMAIN =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] || die "Invalid DOMAIN '$DOMAIN' (use lowercase)."
SITE_NAME=$PROP_SITE_NAME
[[ $SITE_NAME =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || die "Invalid SITE_NAME '$SITE_NAME'."
ACME_EMAIL=$PROP_ACME_EMAIL
[[ $ACME_EMAIL =~ ^[^[:space:]\'@]+@[^[:space:]\'@]+\.[^[:space:]\'@]+$ ]] || die "Invalid ACME_EMAIL '$ACME_EMAIL'."
TRAEFIK_IMAGE=${PROP_TRAEFIK_IMAGE:-$DEFAULT_TRAEFIK}

# Re-inspect OLD_CID/OLD_TAG in case PROJECT changed inside deploy.properties
OLD_CID=$(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT" --filter label=com.docker.compose.service=backend | head -n1)
OLD_ID='' OLD_REF=$(old EDUINNOVATE_IMAGE)
if [[ -n $OLD_CID ]]; then
  OLD_ID=$(docker inspect -f '{{.Image}}' "$OLD_CID")
  [[ -n $OLD_REF ]] || OLD_REF=$(docker inspect -f '{{.Config.Image}}' "$OLD_CID")
fi
OLD_TAG=''; [[ $OLD_REF != *:* ]] || OLD_TAG=${OLD_REF##*:}
[[ -z $OLD_TAG ]] || info "Currently deployed tag: $OLD_TAG"

TAG=$(resolve_tag_choice "$PROP_TAG")
[[ $TAG =~ ^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$ ]] || die "Invalid TAG '$TAG'."
IMAGE="$IMAGE_REPO:$TAG"

RESTORE_DIR=''
if [[ -n $PROP_RESTORE_BACKUP ]]; then
  [[ -d "$KIT_DIR/backups/$PROP_RESTORE_BACKUP" ]] || die "Backup folder not found: $KIT_DIR/backups/$PROP_RESTORE_BACKUP"
  RESTORE_DIR="$KIT_DIR/backups/$PROP_RESTORE_BACKUP"
fi

if [[ $EXISTING == 1 && -n $OLD_TAG ]]; then
  if [[ $TAG == "$OLD_TAG" ]]; then
    warn "Tag $TAG is already deployed on this server. Redeploying $TAG."
    if ! is_true "$PROP_REDEPLOY" && ((AUTO_MODE == 0 && CLI_YES == 0)); then
      confirm 'Redeploy?' || die 'Cancelled; nothing changed.'
    fi
  elif version_gt "$OLD_TAG" "$TAG" && [[ -z $RESTORE_DIR ]]; then
    warn "This is a DOWNGRADE ($OLD_TAG → $TAG). Migrations are not reversed automatically."
    if ((AUTO_MODE == 1 || CLI_YES == 1)); then
      die "Downgrade ($OLD_TAG -> $TAG) in unattended mode requires RESTORE_BACKUP_NAME in deploy.properties."
    fi
    echo '  1) Restore a backup made while running the older version (safe; newer data is lost)'
    echo '  2) Change code only (may break the site)'
    echo '  3) Cancel'
    ask DG 'Choice' 3
    case $DG in
      1) ls -1 "$KIT_DIR/backups" 2>/dev/null || die 'No backups in this kit folder.'
         ask B_NAME 'Backup folder name' ''
         [[ -n $B_NAME && -d $KIT_DIR/backups/$B_NAME ]] || die 'Backup folder not found.'
         RESTORE_DIR="$KIT_DIR/backups/$B_NAME"
         warn "The current database of $SITE_NAME will be OVERWRITTEN."
         ask X 'Type RESTORE to confirm' ''; [[ $X == RESTORE ]] || die 'Cancelled.' ;;
      2) confirm 'I understand the site may stop working. Continue?' || die 'Cancelled.' ;;
      *) die 'Cancelled; nothing changed.' ;;
    esac
  fi
fi

# ───────────────────────────── 3. credentials ────────────────────────
stage 'Credentials'
DB_ROOT_PASSWORD=${PROP_MYSQL_PW:-$DEFAULT_DB_PASSWORD}
ADMIN_PASSWORD=${PROP_ADMIN_PW:-$DEFAULT_ADMIN_PASSWORD}

valid_password "$DB_ROOT_PASSWORD" || die "Invalid MariaDB root password (must not be empty or contain spaces, ' or \\)."
((${#ADMIN_PASSWORD} >= 4)) && valid_password "$ADMIN_PASSWORD" || die "Invalid Administrator password (min 4 characters without spaces, ' or \\)."

if ((CLI_PROMPTS == 1)); then
  if [[ $EXISTING == 1 ]]; then
    read -rsp "${C}?${N} MariaDB root password [default: $DB_ROOT_PASSWORD]: " IN_DB_PW; echo
    [[ -z $IN_DB_PW ]] || DB_ROOT_PASSWORD=$IN_DB_PW
    valid_password "$DB_ROOT_PASSWORD" || die "Invalid MariaDB root password."
  else
    new_password DB_ROOT_PASSWORD 'MariaDB root password' "$DB_ROOT_PASSWORD"
  fi
  if [[ $EXISTING == 0 ]]; then
    new_password ADMIN_PASSWORD 'Frappe Administrator password' "$ADMIN_PASSWORD"
  elif confirm 'Change the Frappe Administrator password?'; then
    new_password NEW_ADMIN_PASSWORD 'new Administrator password' "$ADMIN_PASSWORD"
  fi
else
  info "Using MariaDB root password from configuration (default: 123)."
  if [[ $EXISTING == 1 ]] && is_true "$PROP_CHANGE_ADMIN_PW"; then
    NEW_ADMIN_PASSWORD=$ADMIN_PASSWORD
    info "Will update Frappe Administrator password as configured."
  else
    info "Using Frappe Administrator password from configuration (default: admin)."
  fi
fi

# ───────────────────────────── 4. images ─────────────────────────────
stage 'Pulling the application and service images'
for port in 80 443; do
  other=$(docker ps --filter "publish=$port" --format '{{.Label "com.docker.compose.project"}}|{{.Names}}' | grep -v "^$PROJECT|" || true)
  [[ -z $other ]] || die "Port $port is used by another container: ${other#*|}. Nothing changed."
done

if ! step_docker_pull "Pulling image $IMAGE" "$IMAGE"; then
  if docker image inspect "$IMAGE" >/dev/null 2>&1; then
    warn "Registry pull failed, but $IMAGE is already cached locally. Using cached image."
  else
    warn 'Pull failed. A private GHCR image needs a login (token with read:packages).'
    ((AUTO_MODE == 0)) || die 'Pull failed in unattended mode. Run docker login ghcr.io first.'
    confirm 'Log in to ghcr.io now?' || die 'Nothing changed.'
    docker login ghcr.io || die 'GHCR login failed. Nothing changed.'
    step_docker_pull "Pulling image $IMAGE" "$IMAGE" || die 'Pull still failed. Check the tag and your access. Nothing changed.'
  fi
fi
docker run --rm --entrypoint test "$IMAGE" -d /home/frappe/frappe-bench/apps/eduinnovate \
  || die 'This image does not contain the eduinnovate app. Nothing changed.'
success "Image ready: $IMAGE"

# Pre-pull supporting service images (Redis, MariaDB, Traefik) directly attached to the TTY
# so Docker renders native live updating progress bars without line-by-line log spam.
TMP_ENV=$(mktemp "$KIT_DIR/.env.tmp.XXXXXX"); write_env "$TMP_ENV"; ACTIVE_ENV=$TMP_ENV
dc config -q || die 'Compose configuration is invalid.'
step_compose_pull 'Pulling supporting service images (Redis, MariaDB, Traefik)' redis-cache redis-queue db traefik

# ───────────────────────────── 5. data services ──────────────────────
stage 'Starting MariaDB and Redis'

# A new database must have its password saved before it is initialised
if [[ $EXISTING == 0 ]]; then cp -p "$TMP_ENV" "$ENV_FILE"; fi
if [[ $EXISTING == 1 ]]; then
  for s in "${APP_SERVICES[@]}"; do
    mapfile -t -O "${#ids[@]}" ids < <(docker ps -q --filter "label=com.docker.compose.project=$PROJECT" --filter "label=com.docker.compose.service=$s")
  done
  ((${#ids[@]} == 0)) || step 'Stopping application services' docker stop "${ids[@]}"
fi

step 'Starting Redis services' dc up -d --wait redis-cache redis-queue
step 'Starting MariaDB service' dc up -d db

# Wait for MariaDB container process to be accepting connections (before password-dependent healthcheck)
DB_UP=0
for _ in $(seq 1 45); do
  if dc exec -T db mariadb-admin ping -h localhost --silent >/dev/null 2>&1 || \
     dc exec -T db mysqladmin ping -h localhost --silent >/dev/null 2>&1 || \
     dc exec -T db bash -c 'cat </dev/null >/dev/tcp/127.0.0.1/3306' >/dev/null 2>&1; then
    DB_UP=1
    break
  fi
  sleep 1
done
((DB_UP == 1)) || die 'MariaDB container did not accept connections within 45s.'

if ! MYSQL_PWD=$DB_ROOT_PASSWORD dc exec -T -e MYSQL_PWD db mariadb -uroot -e 'SELECT 1' >/dev/null 2>>"$LOG"; then
  if is_true "$PROP_AUTO_RESET_DB"; then
    warn "MariaDB rejected password; auto-resetting MariaDB root password to '$DB_ROOT_PASSWORD'..."
    if ! reset_mariadb_root_password "$DB_ROOT_PASSWORD"; then
      ((${#ids[@]} == 0)) || docker start "${ids[@]}" >/dev/null 2>&1 || true
      die 'Automatic MariaDB root password reset failed. Previous services were restarted.'
    fi
    success 'MariaDB root password automatically reset and verified.'
  else
    ((${#ids[@]} == 0)) || docker start "${ids[@]}" >/dev/null 2>&1 || true
    die 'MariaDB rejected the root password. The previous services were restarted.'
  fi
else
  success 'MariaDB root password verified.'
fi

# Back up with the OLD code before anything is changed
if [[ $EXISTING == 1 ]]; then
  [[ -z $OLD_ID ]] || sed -i "s|^EDUINNOVATE_IMAGE=.*|EDUINNOVATE_IMAGE='$OLD_ID'|" "$TMP_ENV"
  STATE=$(site_state)
  if [[ $STATE == ok || ( $STATE == broken && -n $RESTORE_DIR ) ]]; then
    BDIR="$KIT_DIR/backups/$(date +%Y%m%d-%H%M%S)_${OLD_TAG:-unknown}"
    if ! step_progress 30 "Backing up $SITE_NAME" backup_site "$BDIR"; then
      if ((AUTO_MODE == 1 || CLI_YES == 1)); then
        die 'Backup FAILED in unattended mode. Stopped to protect data.'
      fi
      confirm 'Backup FAILED. Continue without a backup?' || die 'Stopped. Run again after fixing the backup.'
    else
      info "Backup saved in $BDIR"
    fi
  fi
  write_env "$TMP_ENV"
  [[ ! -f $ENV_FILE ]] || cp -p "$ENV_FILE" "$KIT_DIR/.env.previous"
fi
mv "$TMP_ENV" "$ENV_FILE"; TMP_ENV=''; ACTIVE_ENV=$ENV_FILE

# ───────────────────────────── 6. application ────────────────────────
stage 'Deploying the application'
step 'Writing bench configuration' dc run --rm --no-deps -T configurator
step 'Refreshing static assets' sync_assets
step 'Starting the backend' dc up -d --no-deps --force-recreate backend

if [[ -n $RESTORE_DIR ]]; then
  step_progress 45 'Restoring the selected backup' restore_site
fi

STATE=$(site_state)
FORCE=''
if [[ $STATE == broken ]]; then
  warn "sites/$SITE_NAME exists but does not work (often a half-finished earlier install)."
  warn 'Recreating it DELETES that site database. Check install.log first if it ever worked.'
  if is_true "$PROP_RECREATE"; then
    info 'RECREATE_BROKEN_SITE=true: automatically recreating broken site.'
    FORCE=--force
  elif ((AUTO_MODE == 1)); then
    die 'Site is broken. Re-run with --recreate-broken (or RECREATE_BROKEN_SITE=true) to replace it.'
  else
    ask X "Type RECREATE to replace it, anything else to stop" ''
    [[ $X == RECREATE ]] || die 'Stopped. The site was left untouched.'
    FORCE=--force
  fi
elif [[ $STATE == absent && $EXISTING == 1 ]]; then
  warn "No site named $SITE_NAME in this deployment. Sites found:"
  app bash -c 'ls sites/*/site_config.json 2>/dev/null | cut -d/ -f2' || true
  if ((AUTO_MODE == 0 && CLI_YES == 0)); then
    confirm "Create a new, empty site $SITE_NAME?" || die 'Stopped. Run again with the correct site name.'
  fi
elif [[ -z $STATE ]]; then
  die "Could not inspect the site. See $LOG"
fi

if [[ $STATE == ok ]]; then
  APPS=$(dc exec -T backend bench --site "$SITE_NAME" list-apps 2>>"$LOG")
  if ! grep -qE '^eduinnovate([[:space:]]|$)' <<<"$APPS"; then
    step_progress 45 'Installing the eduinnovate app' dc exec -T backend bench --site "$SITE_NAME" install-app eduinnovate
  fi
  if ! step_progress 45 'Migrating the database' dc exec -T backend bench --site "$SITE_NAME" migrate; then
    error 'Migration failed. The website stays stopped to protect your data.'
    die "To roll back, run ./install.sh again, choose tag ${OLD_TAG:-<previous>} and restore the backup."
  fi
  step 'Clearing caches' dc exec -T backend bench --site "$SITE_NAME" clear-cache
else
  if [[ -z $ADMIN_PASSWORD ]]; then
    if [[ -n $NEW_ADMIN_PASSWORD ]]; then ADMIN_PASSWORD=$NEW_ADMIN_PASSWORD
    else ADMIN_PASSWORD=$DEFAULT_ADMIN_PASSWORD; fi
    write_env "$ENV_FILE"
  fi
  step_progress 120 "Creating site $SITE_NAME" create_site "$FORCE"
fi

if [[ -n $NEW_ADMIN_PASSWORD ]]; then
  # shellcheck disable=SC2016
  set_admin() { PW=$NEW_ADMIN_PASSWORD dc exec -T -e PW backend bash -c 'bench --site "$1" set-admin-password "$PW"' _ "$SITE_NAME"; }
  step 'Updating the Administrator password' set_admin
  ADMIN_PASSWORD=$NEW_ADMIN_PASSWORD
  write_env "$ENV_FILE"
fi

step 'Starting all services' dc up -d --force-recreate websocket frontend queue-long queue-short scheduler traefik

# ───────────────────────────── 7. verify ─────────────────────────────
stage 'Verifying'
step 'Waiting for the site to answer' check_site_http
sleep 3
DOWN=''
RUNNING=$'\n'$(dc ps --status running --services)$'\n'
for s in "${APP_SERVICES[@]}" traefik db redis-cache redis-queue; do
  [[ $RUNNING == *$'\n'"$s"$'\n'* ]] || DOWN+=" $s"
done
[[ -z $DOWN ]] || die "Not running:$DOWN. Inspect: docker compose -p $PROJECT logs$DOWN"
success 'All services are running.'

HTTPS_NOTE='HTTPS is working.'
if ! { command -v curl >/dev/null && curl -fsS -m 20 "https://$DOMAIN/api/method/ping" >/dev/null 2>&1; }; then
  HTTPS_NOTE="HTTPS not confirmed yet. Check DNS and ports 80/443, then: docker compose -p $PROJECT logs traefik"
fi

cat >"$KIT_DIR/CREDENTIALS.txt" <<CRED
Eduinnovate credentials - KEEP PRIVATE
URL:  https://$DOMAIN
Site: $SITE_NAME

Frappe web login
  Username: Administrator
  Password: ${ADMIN_PASSWORD:-(unchanged, not known to this installer)}

MariaDB database (not for web login)
  Username: root
  Password: $DB_ROOT_PASSWORD
CRED
chmod 600 "$KIT_DIR/CREDENTIALS.txt"

# Remove temporary deploy.properties file after deployment completes
if ((DELETE_PROPS_AFTER == 1 && KEEP_PROPS == 0)) && [[ -f $PROPS_FILE ]]; then
  rm -f "$PROPS_FILE"
  info "Removed temporary properties file: $(basename "$PROPS_FILE")"
fi

printf '%s project=%s image=%s digest=%s\n' "$(date -Is)" "$PROJECT" "$IMAGE" \
  "$(docker image inspect -f '{{join .RepoDigests ","}}' "$IMAGE")" >>"$LOG"

section 'Deployment complete'
printf '  %sURL%s          https://%s\n' "$B" "$N" "$DOMAIN"
printf '  %sSite%s         %s\n' "$B" "$N" "$SITE_NAME"
printf '  %sImage%s        %s\n' "$B" "$N" "$IMAGE"
printf '  %sProject%s      %s\n' "$B" "$N" "$PROJECT"
printf '  %sCredentials%s  %s\n' "$B" "$N" "$KIT_DIR/CREDENTIALS.txt"
if [[ $HTTPS_NOTE == 'HTTPS is working.' ]]; then success "$HTTPS_NOTE"; else warn "$HTTPS_NOTE"; fi