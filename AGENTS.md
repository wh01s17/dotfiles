# Notas para agentes

Anotaciones para quien modifique este repositorio (personas o agentes de IA).
Responde y documenta en español; los mensajes de commit van en inglés, con el
formato `tipo(ámbito): descripción`.

## Comprobaciones

- `./test.sh` corre todas las comprobaciones; `./update.sh` lo ejecuta y se
  detiene si alguna falla.
- Tests de integración de los backports por separado:
  `TEST_DOTFILES=$PWD python3 -m unittest discover -s installer/tests -p 'test_backports.py'`

## Backports de Omarchy y archivos editados localmente

`installer/tools/backport-omarchy.py` aplica los arreglos revisados de
`installer/patches/omarchy-4.0.4-fixes.json` sobre el runtime
(`platform/.local/share/wh01s17`). Cada bloque (`hunk`) se escribe con nombres
de Omarchy (`omarchy` → `wh01s17` se convierte solo). Por cada bloque la
herramienta busca, en este orden:

1. el texto `new`: el bloque ya está aplicado;
2. el texto `superseded`: un cambio posterior reescribió el bloque a propósito;
3. el texto `old`: aplica el arreglo.

Si no encuentra ninguno, falla con `bloque N diferente; revisar antes de
aplicar` y `test.sh` marca **FAIL Instalador y backports**.

**Si editas un archivo del runtime que tiene un bloque en el parche**, actualiza
también el campo `superseded` de ese bloque con el contenido nuevo (en nombres
de Omarchy) en el mismo commit. Archivos con `superseded`:

- `default/hypr/nvidia.lua`: el texto completo del archivo. Se cambió en
  local para usar el backend VA-API `direct` en GPUs sin GSP y desactivar el
  sandbox RDD de Firefox.
- `shell/plugins/panels/monitor/Panel.qml`.

## Hardware

- La configuración de NVIDIA (`default/hypr/nvidia.lua`) se aplica sólo si
  `bin/wh01s17-hw-nvidia` detecta una GPU NVIDIA (vendor `0x10de` en sysfs).
  En equipos sólo AMD o Intel no define ninguna variable.
