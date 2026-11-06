#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
task_platform="${1:?Use: archive.sh ios|mac build-number}"
task_number="${2:?Informe um número de build novo, após conferir o App Store Connect}"
[[ "$task_number" =~ ^[1-9][0-9]{0,3}$ ]] || { echo 'Número de build inválido.' >&2; exit 1; }
task_settings=("CURRENT_PROJECT_VERSION=$task_number")
case "$task_platform" in
  ios) task_scheme='Prometheus'; task_destination='generic/platform=iOS' ;;
  # FluidAudio's Float16 pipeline requires Apple silicon on macOS.
  # Pass this to packages too; a generic destination otherwise builds Intel.
  mac) task_scheme='Prometheus Mac'; task_destination='generic/platform=macOS'; task_settings+=(ARCHS=arm64) ;;
  *) echo 'Plataforma inválida: use ios ou mac.' >&2; exit 1 ;;
esac
task_output="$task_root/build/releases/$task_platform-$task_number"
[[ ! -e "$task_output" ]] || { echo 'Esta preparação já existe; escolha um novo número de build.' >&2; exit 1; }
mkdir -p "$task_output"
task_toolchain="$(xcodebuild -version)"
python3 "$task_root/Release/source-manifest.py" capture \
  --platform "$task_platform" --build "$task_number" --toolchain "$task_toolchain" \
  --output "$task_output/source-manifest.json" > "$task_output/source-capture.log"
printf '%s\n' 'Preparando archive assinado. Nenhum upload ou instalação será feito por este comando.'
xcodebuild -project "$task_root/Presenca.xcodeproj" -scheme "$task_scheme" \
  -configuration Release -destination "$task_destination" \
  -derivedDataPath "$task_root/build/derived-release" \
  -archivePath "$task_output/Prometheus.xcarchive" \
  -disableAutomaticPackageResolution -skipPackageUpdates \
  "${task_settings[@]}" -allowProvisioningUpdates archive \
  > "$task_output/archive.log" 2>&1
python3 "$task_root/Release/source-manifest.py" verify "$task_output/source-manifest.json" \
  > "$task_output/source-verification.log"
# An archive may legitimately have a development signature before export.
# Report the distribution gate without presenting archive creation as upload.
python3 "$task_root/Release/check-artifact.py" "$task_output/Prometheus.xcarchive" || {
  printf '%s\n' 'Archive criado; exportação/assinatura de distribuição ainda necessárias.'
}
