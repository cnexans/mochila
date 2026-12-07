#!/bin/sh
# CA16 (docs/SPEC-MOBILE.md): builds a board with the macOS `lienzo` CLI and exports it as
# <dir>/mac.lienzo for the iPad tests (LienzoPadTests/CA16ArchiveTests, LienzoPadUITests/CA16).
#
#   ca16-fixture.sh <lienzo-cli> <dir> <png>
#
# The library lives in <dir>/mac-home (never the user's library). Contents: a board with a
# sub-board, notes (markdown, checklist, [[wiki link]], color), a column with cards, a link, a
# YouTube video, an image, a reference card, labelled connections and a note written by an agent
# (actor agent:claude-code), so the import also shows agent authorship.
set -eu
CLI="$1"; DIR="$2"; PNG="$3"
mkdir -p "$DIR"
# Cards are written as the user (LIENZO_ACTOR), except the agent note below.
export LIENZO_HOME="$DIR/mac-home" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1 LIENZO_ACTOR=user
rm -rf "$LIENZO_HOME"
L() { "$CLI" --format json "$@" > /dev/null; }

L board new "CA16 Mac"
L board new "Detalle" --parent "/CA16 Mac"
L add note "/CA16 Mac" "# Plan
- [ ] revisar precios
- [x] hablar con el equipo
Ver [[Detalle]] y **negrita**" --at 0,0 --color yellow
L add note "/CA16 Mac" "Riesgo: competencia" --at 340,0 --color red
L add column "/CA16 Mac" "Pendientes" --at 700,0
L add note "/CA16 Mac" "Llamar al proveedor" --in "Pendientes"
L add note "/CA16 Mac" "Enviar presupuesto" --in "Pendientes"
L add link "/CA16 Mac" "https://example.com/articulo" --title "Artículo de ejemplo" --no-fetch --at 0,320
L add link "/CA16 Mac" "https://www.youtube.com/watch?v=dQw4w9WgXcQ" --title "Video demo" --no-fetch --at 340,320
L add image "/CA16 Mac" "$PNG" --title "Foto del tablero" --at 0,640
L link "/CA16 Mac" --to "/CA16 Mac/Detalle" --at 340,640
L add note "/CA16 Mac/Detalle" "Nota dentro del sub-tablero" --at 0,0
L connect "/CA16 Mac#Plan" "/CA16 Mac#Riesgo: competencia" --label "amenaza"
L connect "/CA16 Mac#Plan" "/CA16 Mac#Artículo de ejemplo"
L add note "/CA16 Mac" "Resumen del agente" --at 700,400 --actor agent:claude-code --intent "resumen"

"$CLI" export "/CA16 Mac" --format lienzo --with-children -o "$DIR/mac.lienzo" > /dev/null
echo "$DIR/mac.lienzo"
