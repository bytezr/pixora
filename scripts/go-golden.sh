#!/bin/bash
set -euo pipefail
# Usage: bash scripts/go-golden.sh input.jpg NEW-output-directory
input=${1:?input JPEG required}
output=${2:?new output directory required}
[[ -f "$input" ]] || { echo "Missing input: $input" >&2; exit 2; }
[[ ! -e "$output" ]] || { echo "Output already exists: $output" >&2; exit 2; }
mkdir -p "$output"
binary=$(mktemp /tmp/xpix-go-golden.XXXXXX)
trap 'rm -f "$binary"' EXIT
go build -o "$binary" .
cat > "$output/config.toml" <<'CONFIG'
[watermark]
font_size = 0.01
position = "bottom-center"
opacity = 0.7
color = "#FFFFFF"
margin = 160
[output]
quality = 95
format = "auto"
CONFIG
git rev-parse HEAD > "$output/source-commit.txt"
shasum -a 256 "$input" > "$output/input.sha256"
printf 'command\texit_code\n' > "$output/results.tsv"
failures=0
run() {
    local name=$1
    shift
    local status=0
    "$binary" --config "$output/config.toml" "$@" > "$output/$name.log" 2>&1 || status=$?
    printf '%s\t%s\n' "$name" "$status" >> "$output/results.tsv"
    if [[ $status -eq 0 ]]; then
        echo "$name: PASS"
    else
        failures=$((failures + 1))
        echo "$name: FAILED (see $output/$name.log)"
    fi
}
for preset in NN NEG NCG VV VV2; do
    run "$preset" adjust "$input" --lut "$preset" -o "$output/$preset.jpg"
done
run brightness adjust "$input" -b 20 -o "$output/brightness.jpg"
run crop crop "$input" -x 0 -y 0 -w 256 -h 256 -o "$output/crop.jpg"
run resize resize "$input" -w 1024 -o "$output/resize.jpg"
run watermark watermark "$input" -t '{{.Make}} {{.Model}} | ISO {{.ISO}}' -o "$output/watermark.jpg"
run info info "$input"
run lut lut
shopt -s nullglob
images=("$output"/*.jpg)
if [[ ${#images[@]} -gt 0 ]]; then
    shasum -a 256 "${images[@]}" > "$output/SHA256SUMS"
fi
[[ $failures -eq 0 ]]
