#!/bin/bash
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
version=26.11.9
digest=d5a47bed1b85e1cdfe3cb2f88a02e2db7144f0f8bee541d20b84fafa8fdf6c8d
archive=".build/Xray-core-$version.tar.gz"
mkdir -p .build
if ! command -v go >/dev/null; then
    echo "Установите Go 1.27 или новее (https://go.dev/dl/)." >&2
    exit 1
fi
if [[ ! -f "$archive" ]]; then
    curl --proto '=https' -fLSs --retry 2 --max-time 180 \
        "https://codeload.github.com/XTLS/Xray-core/tar.gz/refs/tags/v$version" -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "$digest  $archive" | shasum -a 256 -c - || {
    echo "Ошибка SHA-256. Проверьте источник и удалите $archive перед повтором." >&2; exit 1;
}
root="$PWD/.build"
sourceDir=$(mktemp -d "$root/src.XXXXXX")
trap 'rm -rf -- "$sourceDir"' EXIT
tar xzf "$archive" -C "$sourceDir" --strip-components=1
cd "$sourceDir"
export GOWORK=off GOTOOLCHAIN=local CGO_ENABLED=0
export GOCACHE="$root/go-build" GOMODCACHE="$root/go-mod"
go build -mod=readonly -trimpath -buildvcs=false -ldflags="-s -w" -o "$root/xray" ./main
go mod verify
cp LICENSE "$root/Xray-LICENSE.txt"
