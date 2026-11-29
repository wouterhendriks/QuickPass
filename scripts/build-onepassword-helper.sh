#!/bin/bash
set -euo pipefail

project_dir="${SRCROOT:?}"
go="${ONEPASSWORD_GO:-}"
if [[ -z "$go" ]]; then
  go="$(command -v go || true)"
  if [[ -z "$go" ]]; then
    for candidate in /opt/homebrew/bin/go /usr/local/bin/go "$project_dir/build/onepassword-toolchain/go/bin/go"; do
      if [[ -x "$candidate" ]]; then go="$candidate"; break; fi
    done
  fi
fi
if [[ ! -x "$go" ]]; then
  echo 'error: Install Go 1.24 or newer to build the 1Password helper.' >&2
  exit 1
fi

export GOCACHE="${GOCACHE:-$project_dir/build/onepassword-toolchain/cache}"
export GOMODCACHE="${GOMODCACHE:-$project_dir/build/onepassword-toolchain/mod}"
export CGO_CFLAGS="${CGO_CFLAGS:-} -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
export CGO_LDFLAGS="${CGO_LDFLAGS:-} -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
cd "$project_dir/Tools/OnePassword"

helper="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH/SnelWachtwoord 1Password"
binaries=()
for arch in $ARCHS; do
  case "$arch" in
    arm64) go_arch=arm64 ;;
    x86_64) go_arch=amd64 ;;
    *) echo "error: Unsupported macOS architecture $arch" >&2; exit 1 ;;
  esac
  binary="$TARGET_TEMP_DIR/onepassword-$arch"
  GOARCH="$go_arch" CGO_ENABLED=1 "$go" build -mod=readonly -trimpath -ldflags='-s -w' -o "$binary" .
  binaries+=("$binary")
done
/usr/bin/lipo -create "${binaries[@]}" -output "$helper"
# The official SDK loads a library signed by 1Password. Only the nested helper needs this exception.
/usr/bin/codesign --force --options runtime --identifier nl.webwerf.snelwachtwoord.onepassword \
  --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --entitlements "$project_dir/Tools/OnePassword/entitlements.plist" "$helper"
