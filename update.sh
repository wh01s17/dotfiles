#!/usr/bin/env bash
# Actualiza el repositorio, los enlaces y las copias sin personalizar.
set -euo pipefail
repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
exec python3 -B "$repo_dir/installer/tools/update-dotfiles.py" "$@"
