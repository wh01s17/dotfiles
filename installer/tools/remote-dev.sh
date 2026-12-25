#!/usr/bin/env bash
# Prepara el HP Ryzen como servidor de desarrollo del Omen, por SSH.
#   En el HP:    ./installer/tools/remote-dev.sh servidor
#   En el Omen:  ./installer/tools/remote-dev.sh cliente IP_DEL_HP
# Se puede repetir: no pisa repositorios ni archivos .env que ya existan.
set -Eeuo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../lib/common.sh
source "$script_dir/../lib/common.sh"

readonly REMOTE_ALIAS=ryzen
readonly WORKSPACE=workspace
readonly KEY_FILE="$HOME/.ssh/id_ed25519_ryzen"
readonly HARDENING=/etc/ssh/sshd_config.d/10-wh01s17-hardening.conf
# Rebuilt on the server: big, or tied to the machine that produced them.
readonly EXCLUDES=(node_modules .venv venv __pycache__ .output .nuxt dist dist-e2e
  test-results playwright-report .pnpm-store)

usage() {
  cat <<'USAGE'
Uso: remote-dev.sh servidor
     remote-dev.sh cliente IP [--usuario NOMBRE] [repo...]

  servidor   En el HP: instala y activa SSH, abre el firewall y muestra el
             comando que hay que ejecutar en el Omen.
  cliente    En el Omen: crea la clave, configura `ssh ryzen`, desactiva el
             acceso por contraseña del HP, copia los repos y prepara sus
             dependencias y navegadores de Playwright.

Sin repos indicados copia los de ~/workspace que usan @playwright/test.
Los que ya existen en el HP no se tocan; sólo se copian los .env que falten.
USAGE
}

# --- HP ----------------------------------------------------------------------

cmd_server() {
  local -a missing=()
  local package ip
  for package in openssh rsync; do
    pacman -Q "$package" >/dev/null 2>&1 || missing+=("$package")
  done
  if ((${#missing[@]})); then
    log "Instalando ${missing[*]}"
    sudo pacman -S --needed "${missing[@]}"
  fi

  log 'Activando SSH'
  sudo ssh-keygen -A >/dev/null
  sudo systemctl enable --now sshd.service
  if command -v ufw >/dev/null; then
    # Same rule as wh01s17-setup-security-sshd, so its remove command clears it.
    sudo ufw limit 22/tcp comment wh01s17-sshd >/dev/null
  fi

  ip=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
  log 'HP listo. Huella que debe mostrar el Omen al conectarse:'
  ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
  log 'Ahora ejecuta esto en el Omen:'
  # shellcheck disable=SC2088 # shown to be typed, not expanded
  info "~/dotfiles/installer/tools/remote-dev.sh cliente ${ip:-IP_DEL_HP} --usuario $USER"
}

# Runs on the HP, started by the client through `zsh -ic` so that .zshrc puts
# NVM's Node on PATH.
cmd_prepare() {
  local repo dir failed=()
  local -a browsers
  if ! command -v node >/dev/null; then
    [[ -r /usr/share/nvm/init-nvm.sh ]] || die 'Falta Node y no está instalado NVM.'
    log 'Instalando Node LTS con NVM'
    set +eu
    # shellcheck disable=SC1091
    source /usr/share/nvm/init-nvm.sh
    nvm install --lts
    set -eu
    command -v node >/dev/null || die 'No se pudo instalar Node.'
  fi
  command -v pnpm >/dev/null || npm install -g pnpm

  for repo in "$@"; do
    dir="$HOME/$WORKSPACE/$repo"
    [[ -f $dir/pnpm-lock.yaml ]] || continue
    log "Dependencias de $repo"
    if ! (cd "$dir" && pnpm install --frozen-lockfile); then
      failed+=("$repo: pnpm install")
      continue
    fi
    compgen -G "$dir/playwright.config.*" >/dev/null || continue
    browsers=(chromium)
    if grep -q 'Desktop Firefox' "$dir"/playwright.config.*; then
      browsers+=(firefox)
    fi
    (cd "$dir" && pnpm exec playwright install "${browsers[@]}") ||
      failed+=("$repo: navegadores de Playwright")
    if grep -q "channel: 'chrome'" "$dir"/playwright.config.* &&
      ! command -v google-chrome-stable >/dev/null; then
      failed+=("$repo: necesita Google Chrome (paquete AUR google-chrome)")
    fi
  done

  if ((${#failed[@]})); then
    warn 'Quedó pendiente:'
    printf '    - %s\n' "${failed[@]}" >&2
    return 1
  fi
}

# --- Omen --------------------------------------------------------------------

write_ssh_config() {
  local ip=$1 user=$2 config="$HOME/.ssh/config"
  install -d -m 700 "$HOME/.ssh"
  # Its own file: running this again with another IP only rewrites this one.
  install -m 600 /dev/stdin "$HOME/.ssh/wh01s17-ryzen.conf" <<CONF
# Escrito por ~/dotfiles/installer/tools/remote-dev.sh
Host $REMOTE_ALIAS
    HostName $ip
    User $user
    IdentityFile $KEY_FILE
    LocalForward 5173 localhost:5173
    LocalForward 4173 localhost:4173
CONF
  [[ -e $config ]] || install -m 600 /dev/null "$config"
  if ! grep -qxF 'Include wh01s17-ryzen.conf' "$config"; then
    # First line: after a Host block, Include would only apply to that host.
    # Written through the path, so a symlinked config stays a symlink.
    local current
    current=$(<"$config")
    printf 'Include wh01s17-ryzen.conf\n\n%s\n' "$current" >"$config"
  fi
}

playwright_repos() {
  local package
  for package in "$HOME/$WORKSPACE"/*/package.json; do
    [[ -f $package ]] || continue
    if grep -q '"@playwright/test"' "$package"; then
      basename "$(dirname "$package")"
    fi
  done
}

copy_repo() {
  local repo=$1 source="$HOME/$WORKSPACE/$1" partial="$WORKSPACE/.$1.parcial" name
  local -a excludes=()
  # shellcheck disable=SC2029 # validated names, expanded here on purpose
  if ssh "${SSH_OPTS[@]}" "$REMOTE_ALIAS" "test -e '$WORKSPACE/$repo'"; then
    info "$repo ya está en el HP; sólo se copian los .env que falten."
    if [[ -n $(git -C "$source" status --porcelain 2>/dev/null) ]]; then
      warn "$repo tiene cambios sin commit en este equipo; súbelos con git."
    fi
    git -C "$source" ls-files -z --others --ignored --exclude-standard -- '.env*' '**/.env*' |
      { grep -zv 'node_modules/' || true; } |
      rsync -a --ignore-existing --from0 --files-from=- -e "$RSYNC_SSH" \
        "$source/" "$REMOTE_ALIAS:$WORKSPACE/$repo/"
    return
  fi
  for name in "${EXCLUDES[@]}"; do excludes+=(--exclude="$name/"); done
  # Renamed only when complete, so an interrupted copy is resumed next time.
  rsync -a --partial --info=progress2 "${excludes[@]}" -e "$RSYNC_SSH" \
    "$source/" "$REMOTE_ALIAS:$partial/"
  # shellcheck disable=SC2029
  ssh "${SSH_OPTS[@]}" "$REMOTE_ALIAS" "mv -T '$partial' '$WORKSPACE/$repo'"
}

cmd_client() {
  local ip="" user=$USER repo key
  local -a repos=()
  while (($#)); do
    case $1 in
      --usuario) user=${2:?falta el nombre de usuario}; shift 2 ;;
      -*) die "Opción desconocida: $1" ;;
      *) if [[ -z $ip ]]; then ip=$1; else repos+=("$1"); fi; shift ;;
    esac
  done
  [[ $ip =~ ^[A-Za-z0-9][A-Za-z0-9.:-]*$ ]] || { usage; die 'Falta la IP del HP.'; }
  [[ $user =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || die "Usuario no válido: $user"
  command -v rsync >/dev/null || die 'Falta rsync: sudo pacman -S rsync'
  ((${#repos[@]})) || mapfile -t repos < <(playwright_repos)
  for repo in "${repos[@]}"; do
    [[ $repo =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ && -d $HOME/$WORKSPACE/$repo ]] ||
      die "No existe ~/$WORKSPACE/$repo"
  done

  log "Configurando ssh $REMOTE_ALIAS"
  write_ssh_config "$ip" "$user"
  [[ -f $KEY_FILE ]] || ssh-keygen -q -t ed25519 -N '' -C omen-ryzen -f "$KEY_FILE"
  key=$(<"$KEY_FILE.pub")

  # One shared connection: the firewall rate-limits new ones.
  local control_dir
  control_dir=$(mktemp -d)
  SSH_OPTS=(-o ClearAllForwardings=yes -o ControlMaster=auto
    -o "ControlPath=$control_dir/ssh" -o ControlPersist=60)
  RSYNC_SSH="ssh ${SSH_OPTS[*]}"
  # shellcheck disable=SC2064 # the path is local to this function
  trap "ssh -o ControlPath='$control_dir/ssh' -O exit $REMOTE_ALIAS 2>/dev/null || true; rm -rf '$control_dir'" EXIT

  if ! ssh "${SSH_OPTS[@]}" -o BatchMode=yes "$REMOTE_ALIAS" true 2>/dev/null; then
    log 'Autorizando la clave (compara la huella y escribe la contraseña del HP)'
    ssh-copy-id -i "$KEY_FILE.pub" -o ClearAllForwardings=yes "$REMOTE_ALIAS"
  fi
  # shellcheck disable=SC2029
  if ! ssh "${SSH_OPTS[@]}" "$REMOTE_ALIAS" "test -e $HARDENING"; then
    log 'Desactivando el acceso por contraseña en el HP (pide sudo)'
    # shellcheck disable=SC2029
    ssh -t "${SSH_OPTS[@]}" "$REMOTE_ALIAS" \
      "export WH01S17_PATH=\$HOME/.local/share/wh01s17; PATH=\$WH01S17_PATH/bin:\$PATH wh01s17-setup-security-sshd --key='$key'"
  fi

  if ((${#repos[@]})); then
    log "Copiando repos: ${repos[*]}"
    # shellcheck disable=SC2029
    ssh "${SSH_OPTS[@]}" "$REMOTE_ALIAS" "mkdir -p '$WORKSPACE'"
    for repo in "${repos[@]}"; do
      info "$repo"
      copy_repo "$repo"
    done
    # shellcheck disable=SC2029
    ssh -t "${SSH_OPTS[@]}" "$REMOTE_ALIAS" \
      "zsh -ic '\$HOME/dotfiles/installer/tools/remote-dev.sh preparar ${repos[*]}'" ||
      warn 'La preparación no terminó; corrige lo indicado y repite este comando.'
  fi

  log 'Listo. Para trabajar en el HP:'
  info "kitten ssh $REMOTE_ALIAS"
}

case ${1:-} in
  servidor) cmd_server ;;
  cliente) shift; cmd_client "$@" ;;
  preparar) shift; cmd_prepare "$@" ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
