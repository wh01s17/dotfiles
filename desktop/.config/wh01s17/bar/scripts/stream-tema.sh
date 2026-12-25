#!/usr/bin/env bash
# Tema del stream: elige el de los overlays de OBS desde la barra.
# Los temas salen de config.js en overlays-obs; obs/tema.mjs los lista y los cambia.
set -euo pipefail

OVERLAYS_DIR="${OVERLAYS_OBS_DIR:-$HOME/workspace/overlays-obs}"
THEME_CLI="$OVERLAYS_DIR/obs/tema.mjs"
# Va literal en el JSON: la barra lo expande al ejecutar la acción.
# shellcheck disable=SC2016
SELF='$HOME/.config/wh01s17/bar/scripts/stream-tema.sh'

notify_error() {
  notify-send -a wh01s17 -u critical "Tema del stream" "$1" >/dev/null 2>&1 || true
}

# Sin el repo de los overlays (otro equipo) el módulo queda oculto.
available() {
  [[ -f "$THEME_CLI" ]] && command -v node >/dev/null
}

print_status() {
  local themes obs="false"

  available || return 0
  if ! themes="$(node "$THEME_CLI" 2>/dev/null)"; then
    jq -cn '{text: "󰐻 !", class: "error", tooltip: "No se pudieron leer los temas: revisa config.js en overlays-obs"}'
    return
  fi
  if pgrep -x obs >/dev/null; then obs="true"; fi

  jq -c --argjson obs "$obs" --arg self "$SELF" '
    # Iconos de config.js en Nerd Font.
    def glyph: {
      redes: "󰛳", bandera: "󰈿", robot: "󰚩", codigo: "󰅩",
      cartas: "󰘸", ajedrez: "󰡘", guitarra: "󰋄", sobres: "󰏗"
    }[.icon] // "󰐻";
    .current as $current
    | (.themes[] | select(.name == $current)) as $now
    | {
        text: "<font color=\u0027\($now.accent)\u0027>\($now | glyph) \($now.name)</font>",
        class: (if $obs then "active" else "closed" end),
        tooltip: "Tema del stream: \($now.topic)\n\nClic izquierdo: abrir panel\nClic derecho: elegir tema",
        panel: {
          icon: ($now | glyph),
          title: "Tema del stream",
          subtitle: $now.topic,
          sectionTitle: "ESTADO",
          actionsTitle: "TEMAS",
          rows: [
            (if $obs
              then {icon: "󰄬", label: "OBS", detail: "Se aplica en unos 2 segundos", value: "Abierto"}
              else {icon: "󰅖", label: "OBS", detail: "Se aplicará al abrirlo", value: "Cerrado"}
            end),
            {icon: "󰕃", label: "Título en Twitch", detail: $now.title, value: " "}
          ],
          actions: [
            .themes[]
            | {
                icon: glyph,
                label: .name,
                command: "\($self) set \(.name | @sh)",
                active: (.name == $current)
              }
          ]
        }
      }
  ' <<< "$themes"
}

set_theme() {
  local error

  if ! available; then
    notify_error "No encontré overlays-obs en $OVERLAYS_DIR"
    return 1
  fi
  if ! error="$(node "$THEME_CLI" "$1" 2>&1 >/dev/null)"; then
    notify_error "$error"
    printf '%s\n' "$error" >&2
    return 1
  fi
}

theme_menu() {
  local choice tab themes
  local -a options

  if ! available || ! themes="$(node "$THEME_CLI" 2>/dev/null)"; then
    notify_error "No se pudieron leer los temas de $OVERLAYS_DIR"
    return 1
  fi
  tab=$'\t'
  mapfile -t options < <(jq -r '.themes[] | "\t\(.name)\t\(.topic)"' <<< "$themes")
  choice="$(wh01s17 menu select "Tema del stream" "${options[@]}" -- --width 420 || true)"
  choice="${choice%%"$tab"*}"
  if [[ -n "$choice" ]]; then set_theme "$choice"; fi
}

case "${1:-print}" in
  print) print_status ;;
  set) set_theme "${2:?falta el nombre del tema}" ;;
  menu) theme_menu ;;
  *)
    echo "Uso: $0 {print|set <tema>|menu}" >&2
    exit 2
    ;;
esac
