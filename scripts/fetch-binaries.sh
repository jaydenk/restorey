#!/usr/bin/env bash
# Put the pinned restic and rest-server (darwin_arm64) into vendor/. No Homebrew binaries.
#
# restic is built here, from the upstream release's source archive (checked against the SHA256SUMS published
# with the release) with Restorey's patch applied (patches/restic-<version>.patch): a backup can leave out
# extended attributes named in RESTIC_BACKUP_EXCLUDE_XATTR, which upstream restic can't (its issue #21775), and
# skip items marked not for backup when RESTIC_BACKUP_SKIP_MARKED=1. The build
# needs Go (https://go.dev/dl, or `brew install go`); its modules are fetched by Go itself and checked against the
# go.sum inside that verified archive.
#
# rest-server (only the tests use it) is the upstream release binary, verified against its SHA256SUMS.
set -euo pipefail
cd "$(dirname "$0")/.."

RESTIC_UPSTREAM_VERSION="0.20.0"
# What `restic version` prints for the patched build: the patch sets it, and it is in every snapshot it makes.
RESTIC_VERSION="${RESTIC_UPSTREAM_VERSION}-restorey.2"
RESTIC_PATCH="patches/restic-${RESTIC_VERSION}.patch"
REST_SERVER_VERSION="0.14.0"
VENDOR="vendor"
mkdir -p "$VENDOR"

# download_verified <release base url> <asset> <label>: fetches the asset and checks it
# against the release's SHA256SUMS. Removes the asset and exits on a mismatch.
download_verified() {
  local base_url="$1" asset="$2" sums="$VENDOR/SHA256SUMS.$3"
  curl -fsSL -o "$VENDOR/$asset" "$base_url/$asset"
  curl -fsSL -o "$sums" "$base_url/SHA256SUMS"
  local expected actual
  expected=$(awk -v a="$asset" '$2 == a {print $1}' "$sums")
  actual=$(shasum -a 256 "$VENDOR/$asset" | awk '{print $1}')
  if [[ -z "$expected" || "$expected" != "$actual" ]]; then
    echo "error: checksum mismatch for $asset (expected '$expected', got '$actual')" >&2
    rm -f "${VENDOR:?}/${asset:?}"
    exit 1
  fi
  echo "checksum OK: $asset ($actual)"
}

# A cached binary is used only if it still hashes to what was recorded when it was extracted from a
# release asset that matched SHA256SUMS (vendor/<name>.sha256, written below). A missing record, a
# changed binary or another version means a fresh, verified download.
cached_binary_ok() {
  local name="$1" record="$VENDOR/$1.sha256"
  [[ -x "$VENDOR/$name" && -f "$record" ]] || return 1
  [[ "$(shasum -a 256 "$VENDOR/$name" | awk '{print $1}')" == "$(cat "$record")" ]] || {
    echo "warning: cached $name doesn't match its recorded checksum; downloading it again" >&2
    return 1
  }
}

# record_binary <name>: notes the checksum of a binary just extracted from a verified asset.
record_binary() {
  shasum -a 256 "$VENDOR/$1" | awk '{print $1}' > "$VENDOR/$1.sha256"
}

# restic: the verified source archive, Restorey's patch, then a build as upstream's build.go does it (no cgo,
# -trimpath, the grpc modules left out), without the self-update command: a patched build must not replace itself
# with an upstream one. The cached binary is used only while it is the one built from this patch.
patch_sum=$(shasum -a 256 "$RESTIC_PATCH" | awk '{print $1}')
if cached_binary_ok restic && [[ "$("$VENDOR/restic" version)" == "restic ${RESTIC_VERSION} "* ]] \
    && [[ -f "$VENDOR/restic.patch.sha256" && "$(cat "$VENDOR/restic.patch.sha256")" == "$patch_sum" ]]; then
  echo "restic ${RESTIC_VERSION} already present (checksum OK)"
else
  command -v go >/dev/null || {
    echo "error: Go is needed to build restic with Restorey's patch (https://go.dev/dl, or: brew install go)" >&2
    exit 1
  }
  asset="restic-${RESTIC_UPSTREAM_VERSION}.tar.gz"
  download_verified "https://github.com/restic/restic/releases/download/v${RESTIC_UPSTREAM_VERSION}" "$asset" restic
  build_dir=$(mktemp -d)
  tar -xzf "$VENDOR/$asset" -C "$build_dir"
  source_dir="$build_dir/restic-${RESTIC_UPSTREAM_VERSION}"
  patch -d "$source_dir" -p1 --quiet < "$RESTIC_PATCH"
  # The patch's own tests (skipping items marked not for backup) run first: a failure stops here, before any build.
  (cd "$source_dir" && GOTOOLCHAIN=local GOFLAGS=-mod=readonly \
    go test ./internal/archiver -run 'Marked|TimeMachine' -count=1)
  # GOTOOLCHAIN=local: build with the Go that is installed, or fail saying it is too old, never fetch another.
  (cd "$source_dir" && CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 GOTOOLCHAIN=local GOFLAGS=-mod=readonly \
    go build -trimpath -tags disable_grpc_modules -ldflags "-s -w" -o "$OLDPWD/$VENDOR/restic" ./cmd/restic)
  chmod +x "$VENDOR/restic"
  record_binary restic
  echo "$patch_sum" > "$VENDOR/restic.patch.sha256"
  # Go's module cache is read-only, should the build have put it under the temporary folder.
  chmod -R u+w "$build_dir" 2>/dev/null || true
  rm -rf "${build_dir:?}"
  rm -f "${VENDOR:?}/${asset:?}"
fi
"$VENDOR/restic" version
[[ "$("$VENDOR/restic" version)" == "restic ${RESTIC_VERSION} "* ]] || {
  echo "error: vendor/restic is not restic ${RESTIC_VERSION}" >&2
  exit 1
}

# rest-server ships as a tar.gz holding a directory with the executable inside.
if cached_binary_ok rest-server && [[ "$("$VENDOR/rest-server" --version)" == *"${REST_SERVER_VERSION}"* ]]; then
  echo "rest-server ${REST_SERVER_VERSION} already present (checksum OK)"
else
  asset="rest-server_${REST_SERVER_VERSION}_darwin_arm64.tar.gz"
  download_verified "https://github.com/restic/rest-server/releases/download/v${REST_SERVER_VERSION}" "$asset" rest-server
  extract_dir=$(mktemp -d)
  tar -xzf "$VENDOR/$asset" -C "$extract_dir"
  binary=$(find "$extract_dir" -type f -name rest-server | head -1)
  [[ -n "$binary" ]] || { echo "error: no rest-server executable in $asset" >&2; exit 1; }
  cp "$binary" "$VENDOR/rest-server"
  chmod +x "$VENDOR/rest-server"
  record_binary rest-server
  rm -rf "${extract_dir:?}"
  rm -f "${VENDOR:?}/${asset:?}"
fi
"$VENDOR/rest-server" --version
