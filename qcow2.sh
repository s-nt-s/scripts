#!/usr/bin/env bash

set -Eeuo pipefail

readonly RESERVE_BYTES=$((64 * 1024 * 1024))
tmp_file=""

cleanup() {
	if [[ -n "$tmp_file" && -e "$tmp_file" ]]; then
		rm -f -- "$tmp_file"
	fi
}

on_error() {
	local status=$?
	printf 'Error en línea %s: %s\n' "$LINENO" "$BASH_COMMAND" >&2
	exit "$status"
}

trap cleanup EXIT
trap on_error ERR

usage() {
	printf 'Uso: %s IMAGEN.qcow2 [IMAGEN.qcow2 ...]\n' "${0##*/}"
	printf 'Repara y compacta imágenes qcow2 (las máquinas virtuales deben estar apagadas).\n'
}

if [[ ${1:-} == "--help" ]]; then
	usage
	exit 0
fi
if [[ $# -eq 0 ]]; then
	usage >&2
	exit 2
fi
if ! command -v qemu-img >/dev/null 2>&1; then
	printf 'Error: no se encuentra qemu-img.\n' >&2
	exit 127
fi
if ! command -v jq >/dev/null 2>&1; then
	printf 'Error: no se encuentra jq; instálalo para procesar la salida JSON de qemu-img.\n' >&2
	exit 127
fi

declare -a images=()
declare -A required_by_device=() available_by_device=() path_by_device=()

printf 'Comprobando imágenes y espacio disponible...\n'
for arg in "$@"; do
	image=$(realpath -e -- "$arg")
	if [[ ! -f $image || ! -r $image || ! -w $image ]]; then
		printf 'Error: la imagen debe ser un fichero legible y escribible: %s\n' "$arg" >&2
		exit 1
	fi

	info=$(qemu-img info --output=json "$image")
	format=$(jq -er '.format // empty' <<<"$info")
	if [[ $format != qcow2 ]]; then
		printf 'Error: %s no es una imagen qcow2 (formato: %s).\n' "$image" "${format:-desconocido}" >&2
		exit 1
	fi

	backing=$(jq -r '."backing-filename" // empty' <<<"$info")
	if [[ -n $backing ]]; then
		printf 'Error: %s tiene una imagen base («backing file»); no se modificará para evitar aplanar la cadena accidentalmente.\n' "$image" >&2
		exit 1
	fi

	measure=$(qemu-img measure --output=json -f qcow2 -O qcow2 "$image")
	output_size=$(jq -er 'if .["fully-allocated"] | type == "number" then .["fully-allocated"] else empty end' <<<"$measure")
	if [[ ! $output_size =~ ^[0-9]+$ ]]; then
		printf 'Error: qemu-img no pudo estimar el espacio de salida para %s.\n' "$image" >&2
		exit 1
	fi

	dir=$(dirname -- "$image")
	device=$(stat -c '%d' -- "$dir")
	if [[ -z ${required_by_device[$device]+x} ]]; then
		required_by_device[$device]=0
		available=$(df --output=avail -B1 -- "$dir" | awk 'NR == 2 {print $1}')
		if [[ ! $available =~ ^[0-9]+$ ]]; then
			printf 'Error: no se pudo determinar el espacio libre en %s.\n' "$dir" >&2
			exit 1
		fi
		available_by_device[$device]=$available
		path_by_device[$device]=$dir
	fi

	required_by_device[$device]=$((required_by_device[$device] + output_size))
	images+=("$image")
done

for device in "${!required_by_device[@]}"; do
	required=$((required_by_device[$device] + RESERVE_BYTES))
	available=${available_by_device[$device]}
	if (( available < required )); then
		printf 'Error: espacio insuficiente en %s: disponibles %s bytes; se requieren hasta %s bytes (incluye reserva de 64 MiB). No se ha modificado ninguna imagen.\n' \
			"${path_by_device[$device]}" "$available" "$required" >&2
		exit 1
	fi
done

printf 'Espacio suficiente. Iniciando reparación y compactación...\n'
for image in "${images[@]}"; do
	printf '\n==> %s\n' "$image"

	# qemu-img check puede devolver 1, 3 o 4 cuando ha corregido problemas.
	if qemu-img check -r all "$image"; then
		:
	else
		status=$?
		case $status in
			1|3|4) ;;
			*) printf 'Error: qemu-img no pudo reparar %s (código %d).\n' "$image" "$status" >&2; exit "$status" ;;
		esac
	fi
	qemu-img check "$image"

	base=${image##*/}
	tmp_file=$(mktemp --tmpdir="$(dirname -- "$image")" ".${base}.qcow2.XXXXXXXX")
	# qemu-img espera crear el destino; mktemp solo se usa para reservar un nombre único.
	rm -f -- "$tmp_file"
	qemu-img convert -p -f qcow2 -O qcow2 -S 4k "$image" "$tmp_file"
	qemu-img check "$tmp_file"
	cp --attributes-only --preserve=all -- "$image" "$tmp_file"
	mv -f -- "$tmp_file" "$image"
	tmp_file=""

	printf 'Reparada y compactada correctamente.\n'
done
