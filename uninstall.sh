#!/usr/bin/env bash
set -Eeuo pipefail
KIT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ $EUID -ne 0 ]]; then exec sudo bash "$KIT_DIR/uninstall.sh" "$@"; fi
# shellcheck source=lib/ui.sh
source "$KIT_DIR/lib/ui.sh"

banner 'Uninstaller'
command -v docker >/dev/null || die 'Docker is not installed.'
docker info >/dev/null 2>&1 || die 'Docker is not running.'

PROJECT=$(env_get "$KIT_DIR/.env" COMPOSE_PROJECT_NAME)
ask PROJECT 'Compose project to remove' "$PROJECT"
[[ $PROJECT =~ ^[a-z0-9][a-z0-9_-]{1,40}$ ]] || die 'Invalid project name.'

FILTER="label=com.docker.compose.project=$PROJECT"
mapfile -t CONTAINERS < <(docker ps -a --filter "$FILTER" --format '{{.Names}}')
mapfile -t VOLUMES < <(docker volume ls -q --filter "$FILTER")
mapfile -t NETWORKS < <(docker network ls --filter "$FILTER" --format '{{.Name}}')
((${#CONTAINERS[@]} + ${#VOLUMES[@]} + ${#NETWORKS[@]})) || die "Nothing found for project '$PROJECT'."

IMAGES=$(docker ps -a --filter "$FILTER" --format '{{.Image}}')
if [[ $IMAGES != *eduinnovate* ]]; then
  warn "No container in '$PROJECT' uses an eduinnovate image. Make sure this is the right project."
  confirm 'Continue anyway?' || die 'Cancelled.'
fi

section "Resources of project '$PROJECT'"
printf '  container  %s\n' "${CONTAINERS[@]:-none}"
printf '  network    %s\n' "${NETWORKS[@]:-none}"
printf '  volume     %s\n' "${VOLUMES[@]:-none}"

section 'What should be removed?'
echo '  1) Containers and network only (all data is KEPT)'
echo '  2) Everything, including all data'
echo '  3) Cancel'
ask CHOICE 'Choice' 3
case $CHOICE in
  1) confirm 'Remove containers and network?' || die 'Cancelled.' ;;
  2) warn 'This PERMANENTLY deletes the database, uploaded and private files, site configuration,'
     warn 'logs, queued jobs and TLS certificates. It cannot be undone.'
     ask A "Type the project name ($PROJECT)" ''; [[ $A == "$PROJECT" ]] || die 'Cancelled.'
     ask A 'Type DELETE-DATA' ''; [[ $A == DELETE-DATA ]] || die 'Cancelled.' ;;
  *) info 'Nothing was changed.'; exit 0 ;;
esac

for c in "${CONTAINERS[@]}"; do docker rm -f -v "$c" >/dev/null && success "Removed container $c"; done
for n in "${NETWORKS[@]}"; do docker network rm "$n" >/dev/null && success "Removed network $n"; done

if [[ $CHOICE == 2 ]]; then
  for v in "${VOLUMES[@]}"; do docker volume rm "$v" >/dev/null && success "Removed volume $v"; done
  if [[ $(env_get "$KIT_DIR/.env" COMPOSE_PROJECT_NAME) == "$PROJECT" ]] \
     && confirm 'Also delete .env and CREDENTIALS.txt for this deployment?'; then
    rm -f -- "$KIT_DIR/.env" "$KIT_DIR/.env.previous" "$KIT_DIR/CREDENTIALS.txt" "$KIT_DIR/deploy.properties"
  fi
  info 'The kit folder, backups/ and Docker images were not removed.'
else
  info 'Data kept. Run ./install.sh and choose option 3 to start again.'
fi
success 'Uninstall finished.'
