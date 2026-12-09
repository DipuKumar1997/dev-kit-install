# shellcheck shell=bash
# Terminal UI helpers shared by install.sh and uninstall.sh
if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-dumb} != dumb ]]; then
  R=$'\e[31m' G=$'\e[32m' Y=$'\e[33m' C=$'\e[36m' M=$'\e[35m' B=$'\e[1m' D=$'\e[2m' N=$'\e[0m'
else
  R='' G='' Y='' C='' M='' B='' D='' N=''
fi

info()    { printf '%s[INFO]%s    %s\n' "$C" "$N" "$*"; }
success() { printf '%s[SUCCESS]%s %s\n' "$G" "$N" "$*"; }
warn()    { printf '%s[WARNING]%s %s\n' "$Y" "$N" "$*"; }
error()   { printf '%s[ERROR]%s   %s\n' "$R" "$N" "$*" >&2; }
die()     { error "$*"; exit 1; }
section() { printf '\n%s%s━━ %s ━━%s\n' "$M" "$B" "$*" "$N"; }

banner() {
  printf '%s%s' "$M" "$B"
  printf '╔══════════════════════════════════════════════╗\n'
  printf '║   EDUINNOVATE  ·  %-27s║\n' "$1"
  printf '╚══════════════════════════════════════════════╝\n'
  printf '%s' "$N"
}

# ask VAR "Question" "default"
ask() {
  local reply
  read -rp "${C}?${N} $2${3:+ ${D}[$3]${N}}: " reply || die 'Input closed.'
  printf -v "$1" '%s' "${reply:-${3:-}}"
}

# confirm "Question"  (default is No)
confirm() {
  local reply
  read -rp "${Y}?${N} $1 [y/N]: " reply || return 1
  [[ $reply =~ ^[Yy]([Ee][Ss])?$ ]]
}

# Read one KEY from an env or .properties file without executing it
env_get() {
  local v
  v=$(sed -nE "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*(.*)/\1/p" "$1" 2>/dev/null | head -n1)
  v=${v%$'\r'}
  # Trim trailing whitespace
  v=${v%"${v##*[![:space:]]}"}
  if [[ ( $v == \'*\' && $v == *\' ) || ( $v == \"*\" && $v == *\" ) ]]; then
    v=${v:1:${#v}-2}
  fi
  printf '%s' "$v"
}

# Render a 0%..100% progress bar with remaining ETA in seconds
# render_bar PERCENT ELAPSED_SEC EST_TOTAL_SEC LABEL
render_bar() {
  local pct=$1 elapsed=$2 est_total=$3 label=${4:-}
  ((pct < 0)) && pct=0
  ((pct > 100)) && pct=100
  local width=28
  local filled=$((pct * width / 100))
  local empty=$((width - filled))
  local bar_filled='' bar_empty='' i
  for ((i = 0; i < filled; i++)); do bar_filled+='█'; done
  for ((i = 0; i < empty; i++)); do bar_empty+='░'; done

  local eta_str='calculating...'
  if ((pct >= 100)); then
    eta_str='0s left'
  elif ((pct > 0 && elapsed > 0)); then
    local rem=$(( (elapsed * (100 - pct)) / pct ))
    if ((pct < 15 && est_total > elapsed)); then
      local static_rem=$((est_total - elapsed))
      rem=$(( (rem + static_rem) / 2 ))
    fi
    ((rem < 1)) && rem=1
    eta_str="${rem}s left"
  elif ((est_total > elapsed)); then
    eta_str="$((est_total - elapsed))s left"
  fi

  printf '%s[%s%s%s%s]%s %s%3d%%%s %s|%s ETA: %-10s %s%s%s' \
    "$D" "$G" "$bar_filled" "$D" "$bar_empty" "$N" \
    "$B" "$pct" "$N" \
    "$D" "$N" "$eta_str" \
    "$C" "$label" "$N"
}
