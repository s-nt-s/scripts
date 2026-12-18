#!/bin/bash
set -uo pipefail

if [[ $# -eq 0 ]]; then
    echo "Tienes que pasar un fichero como argumento"
    exit 1
fi

if [[ ! -f "$1" ]]; then
    echo "$1 no es un fichero"
    exit 0
fi

check_cmd() {
    if ! command -v "$1" &> /dev/null; then
        echo "Error: el comando '$1' no está instalado" >&2
        exit 1
    fi
}

check_cmd unoconv
check_cmd pdfinfo
check_cmd pdftk
check_cmd pdf2ps
check_cmd psnup
check_cmd qpdf

OPTS='^(2|4|8|9|16)$'
ITER=9

if [[ ${2:-} =~ $OPTS ]]; then
    ITER="$2"
fi

# Guías para cortar
# Ancho: 842
#  Alto: 595
if [ $ITER -eq 16 ]; then
    echo "Octavilla 4x4"
    read -r -d '' LINES <<EOF
    0 210.5 moveto 595 210.5 lineto stroke
    0 421 moveto 595 421 lineto stroke
    0 631.5 moveto 595 631.5 lineto stroke

    148.75 0 moveto 148.75 842 lineto stroke
    297.5 0 moveto 297.5 842 lineto stroke
    446.25 0 moveto 446.25 842 lineto stroke
EOF
elif [ $ITER -eq 9 ]; then
    echo "Octavilla 3x3"
    read -r -d '' LINES <<EOF
    0 280.66 moveto 595 280.66 lineto stroke
    0 561.33 moveto 595 561.33 lineto stroke

    198.33 0 moveto 198.33 842 lineto stroke
    396.66 0 moveto 396.66 842 lineto stroke
EOF
elif [ $ITER -eq 8 ]; then
    echo "Octavilla 2x4"
    read -r -d '' LINES <<EOF
    0 210.5 moveto 595 210.5 lineto stroke
    0 421 moveto 595 421 lineto stroke
    0 631.5 moveto 595 631.5 lineto stroke

    297.5 0 moveto 297.5 842 lineto stroke
EOF
elif [ $ITER -eq 4 ]; then
    echo "Octavilla 2x2"
    read -r -d '' LINES <<EOF
    0 421 moveto 595 421 lineto stroke

    297.5 0 moveto 297.5 842 lineto stroke
EOF
elif [ $ITER -eq 2 ]; then
    echo "Octavilla 1x2"
    read -r -d '' LINES <<EOF
    0 421 moveto 595 421 lineto stroke
EOF
fi

read -r -d '' GRID <<EOF
<< /BeginPage
{
    0.7 setgray
    0 setlinewidth
    [6 12] 0 setdash

    $LINES
}
>> setpagedevice
EOF

SOURCE=$(realpath -- "$1")

DIR="$PWD"

cd $(mktemp -d)

echo "Directorio de trabajo: $PWD"

filename=$(basename -- "$1")
extension="${filename##*.}"
filename="${filename%.*}"
extension="${extension,,}"

WORKCOPY="in.pdf"
OUTPUT="$DIR/${filename}"

if [[ "$extension" =~ ^(jpe?g|png|gif|bmp|tiff?)$ ]]; then
    check_cmd identify
    check_cmd convert
    dimensions=$(identify -ping -format '%w %h' "${SOURCE}[0]")
    image_width=
    image_height=
    read -r image_width image_height <<< "$dimensions"
    if [[ ! "$image_width" =~ ^[0-9]+$ || ! "$image_height" =~ ^[0-9]+$ ]]; then
        echo "Error: no se pudieron leer las dimensiones de la imagen" >&2
        exit 1
    fi

    if (( image_width > image_height )); then
        ROTATED_SOURCE="$PWD/source_rotated.tiff"
        if ! convert "$SOURCE" -rotate 90 "$ROTATED_SOURCE"; then
            echo "Error: no se pudo girar la imagen" >&2
            exit 1
        fi
        SOURCE="$ROTATED_SOURCE"
    fi
fi

if [[ "$extension" =~ ^(jpe?g|png|gif|bmp|tiff?)$ ]]; then
    check_cmd img2pdf
    convert "$SOURCE" -background white -alpha remove -alpha off  "$PWD/opaque.tiff"
    img2pdf "$PWD/opaque.tiff" --pagesize A4 --fit into -o "$WORKCOPY"
    if [ $? -ne 0 ]; then
        exit $?
    fi
elif [[ "$extension" != "pdf" ]]; then
    unoconv -f pdf -o "$WORKCOPY" "$SOURCE"
    if [ $? -ne 0 ]; then
        exit $?
    fi
else
    cp "$SOURCE" "$WORKCOPY"
    OUTPUT="${OUTPUT}_${ITER}"
fi

pages=$(pdfinfo "$WORKCOPY" | grep Pages | awk '{print $2}')

if [ $pages -ne 2 ] && [ $pages -ne 1 ]  && [ $pages -ne 3 ]; then
    echo "El número de páginas ha de ser 2 o 1"
    exit 0
fi
if [ $pages -eq 3 ]; then
    echo "Se va a descartar la 3º página"
fi

function build_page {
    PAG=""
    for (( c=1; c<=$ITER; c++ )); do
        PAG="$PAG $1"
    done
    pdftk "$WORKCOPY" cat $PAG output "$1.pdf"
    rot=$(pdfinfo "$1.pdf" | grep "Page rot" | awk '{print $3}')
    if [ $rot -ne 0 ]; then
        pdftk "$1.pdf" cat 1-endnorth output "$1_north.pdf"
        mv "$1_north.pdf" "$1.pdf"
    fi

    size=$(pdfinfo "$1.pdf" | grep "Page size" | awk '{print $3, $5}')
    width=$(echo $size | cut -d' ' -f1)
    height=$(echo $size | cut -d' ' -f2)
    pdf2ps "$1.pdf" "$1.ps"
    psnup -W${width} -H${height} -pa4 -${ITER} "$1.ps" "$1_oct.ps"
    rm "$1.pdf"
    ps2pdf "$1_oct.ps" "$1.pdf"
    rot=$(pdfinfo "$1.pdf" | grep "Page rot" | awk '{print $3}')
    if [ $rot -eq 0 ]; then
        if [ $1 -eq 2 ] && [ $ITER -ne 8 ]; then
            pdftk "$1.pdf" cat 1-endsouth output "$1_rotate.pdf"
            mv "$1_rotate.pdf" "$1.pdf"
        fi
    elif [ $rot -eq 90 ]; then
        if [ $1 -eq 1 ]; then
            pdftk "$1.pdf" cat 1-endleft output "$1_rotate.pdf"
            mv "$1_rotate.pdf" "$1.pdf"
        else
            pdftk "$1.pdf" cat 1-endright output "$1_rotate.pdf"
            mv "$1_rotate.pdf" "$1.pdf"
        fi
    fi
}

build_page 1
if [ $pages -ne 1 ]; then
    build_page 2
fi

cat > grid.ps <<EOF
$GRID
%!PS-Adobe-3.0
%%BoundingBox: 0 0 595 842
%%Pages: 1
%%EndComments
%%Page: 1 1
%%EOF
EOF

gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite \
   -dDEVICEWIDTHPOINTS=595 -dDEVICEHEIGHTPOINTS=842 \
   -dFIXEDMEDIA -sOutputFile=grid.pdf grid.ps


if [[ "$extension" != "pdf" ]]; then
FINAL_OUTPUT="${OUTPUT}_${ITER}.pdf"
else
FINAL_OUTPUT="${OUTPUT}.pdf"
fi
qpdf "1.pdf" --overlay "grid.pdf" --repeat=1 -- "1_grid.pdf"
if [ $pages -ne 1 ]; then
    pdftk 1_grid.pdf 2.pdf cat output "${FINAL_OUTPUT}"
else
    cp "1_grid.pdf" "${FINAL_OUTPUT}"
fi

echo "${FINAL_OUTPUT}"

