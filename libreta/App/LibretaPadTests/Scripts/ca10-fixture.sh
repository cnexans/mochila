#!/bin/sh
# CA10 fixture (docs/APP_NOTES.md "iPad tests"): the Mac CLI builds a notebook with strokes (several tools,
# pressure), highlighter, Markdown + math text, an image and a second page with another paper, and exports it as
# <dir>/mac.libreta. Usage: ca10-fixture.sh <libreta CLI> <dir> <image.png>
set -eu
cli="$1"
dir="$2"
image="$3"
home="$dir/mac-home"
mkdir -p "$home"
run() { "$cli" "$@" --home "$home" > /dev/null; }
run new notebook "CA10 Mac" --cover classic-blue --template grid-5 --paper-color white --size a4
run new stroke "CA10 Mac" --page 1 --tool ballpoint --color "#1C1C1EFF" --width 1.4 \
    --points "60,80,0.2;90,95,0.5;130,120,0.8;170,130,0.6;210,128,0.3"
run new stroke "CA10 Mac" --page 1 --tool fountain --color "#2B59C3FF" --width 2.2 \
    --points "60,160,0.4;110,170,0.9;160,175,0.7;220,168,0.2"
run new stroke "CA10 Mac" --page 1 --tool highlighter --color "#FFD60A66" --width 12 \
    --points "60,220;240,222"
run new stroke "CA10 Mac" --page 1 --random 5 --seed 7
run new text "CA10 Mac" "## Ecuación\nLa fórmula \$x^2 + y^2 = r^2\$ es **clave**." --page 1 --at 60,280
run new image "CA10 Mac" "$image" --page 1 --at 300,80 --width 160
run new page "CA10 Mac" --template dots --paper-color yellow --orientation landscape
run new stroke "CA10 Mac" --page 2 --tool pencil --color "#D0312DFF" --width 1.8 \
    --points "100,100,0.3;200,140,0.6;300,120,0.4"
"$cli" export "CA10 Mac" --format libreta -o "$dir/mac.libreta" --home "$home" > /dev/null
test -s "$dir/mac.libreta"
