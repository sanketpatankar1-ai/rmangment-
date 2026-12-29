#!/usr/bin/env bash
set -euo pipefail

# Stages the embedded OrderRestro server payload for macOS (arm64 or x86_64):
#   - Portable Node.js 22
#   - Portable PostgreSQL 16 (theseus-rs/postgresql-binaries)
#   - NestJS backend (pnpm deploy --prod + prisma generate)
#   - Next.js standalone web app
#
# Usage:
#   ./stage-server-assets.sh --arch arm64 --out /path/to/server

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

ARCH="$(uname -m)"
OUT_DIR=""
CACHE_DIR="$REPO_ROOT/macos/out/download-cache"
NODE_VERSION="22.23.2"
POSTGRES_VERSION="16.15.0"
SKIP_BUILD=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch) ARCH="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --cache-dir) CACHE_DIR="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$OUT_DIR" ]]; then
  echo "Usage: $0 --arch <arm64|x86_64> --out <server-dir>" >&2
  exit 1
fi

case "$ARCH" in
  arm64|aarch64)
    ARCH="arm64"
    NODE_ARCH="darwin-arm64"
    PG_ARCH="aarch64-apple-darwin"
    PRISMA_TARGET="darwin-arm64"
    ;;
  x86_64|amd64)
    ARCH="x86_64"
    NODE_ARCH="darwin-x64"
    PG_ARCH="x86_64-apple-darwin"
    PRISMA_TARGET="darwin"
    ;;
  *)
    echo "Unsupported arch: $ARCH (expected arm64 or x86_64)" >&2
    exit 1
    ;;
esac

NODE_URL="https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-${NODE_ARCH}.tar.gz"
PG_URL="https://github.com/theseus-rs/postgresql-binaries/releases/download/${POSTGRES_VERSION}/postgresql-${POSTGRES_VERSION}-${PG_ARCH}.tar.gz"

mkdir -p "$OUT_DIR" "$CACHE_DIR"

echo "== OrderRestro macOS Server Staging ($ARCH) =="
echo "RepoRoot: $REPO_ROOT"
echo "OutDir:   $OUT_DIR"

# 1. Build workspace packages
if [[ "$SKIP_BUILD" -eq 0 ]]; then
  pushd "$REPO_ROOT" >/dev/null
  echo "-- pnpm install --frozen-lockfile"
  pnpm install --frozen-lockfile

  echo "-- Building @nodedr-restaurant/types"
  pnpm --filter '@nodedr-restaurant/types' build

  echo "-- prisma generate"
  pnpm --filter '@nodedr-restaurant/backend' exec prisma generate

  echo "-- Building backend"
  pnpm --filter '@nodedr-restaurant/backend' build

  echo "-- Building web (standalone)"
  pnpm --filter web build
  popd >/dev/null
fi

# 2. Stage backend via pnpm deploy --prod --legacy --config.node-linker=hoisted
BACKEND_TEMP="$OUT_DIR/_backend_deploy_temp"
BACKEND_OUT="$OUT_DIR/backend"
rm -rf "$BACKEND_TEMP" "$BACKEND_OUT"

pushd "$REPO_ROOT" >/dev/null
echo "-- Staging backend (pnpm deploy)"
pnpm --filter '@nodedr-restaurant/backend' deploy --prod --legacy --config.node-linker=hoisted "$BACKEND_TEMP"
popd >/dev/null

echo "-- Generating Prisma client inside backend deploy target ($PRISMA_TARGET)"
pushd "$BACKEND_TEMP" >/dev/null
DATABASE_URL="postgresql://placeholder:placeholder@localhost:5432/placeholder" \
  PRISMA_CLI_BINARY_TARGETS="$PRISMA_TARGET" \
  node "$BACKEND_TEMP/node_modules/prisma/build/index.js" generate
popd >/dev/null

cp -R "$REPO_ROOT/apps/backend/dist" "$BACKEND_TEMP/dist"

# Keep only runtime files
for item in "$BACKEND_TEMP"/* "$BACKEND_TEMP"/.[!.]*; do
  [[ -e "$item" ]] || continue
  base="$(basename "$item")"
  case "$base" in
    node_modules|dist|prisma|prisma.config.ts|package.json) ;;
    *) rm -rf "$item" ;;
  esac
done

mkdir -p "$BACKEND_OUT"
node "$REPO_ROOT/windows/msix/dereference-copy.js" "$BACKEND_TEMP" "$BACKEND_OUT"
rm -rf "$BACKEND_TEMP"

if [[ ! -f "$BACKEND_OUT/dist/src/main.js" ]]; then
  echo "ERROR: backend/dist/src/main.js missing" >&2
  exit 1
fi

# 3. Stage web standalone output
WEB_OUT="$OUT_DIR/web"
STANDALONE_DIR="$REPO_ROOT/apps/web/.next/standalone"
if [[ ! -d "$STANDALONE_DIR" ]]; then
  echo "ERROR: apps/web/.next/standalone not found" >&2
  exit 1
fi

rm -rf "$WEB_OUT"
mkdir -p "$WEB_OUT"
node "$REPO_ROOT/windows/msix/dereference-copy.js" "$STANDALONE_DIR" "$WEB_OUT"

if [[ -d "$REPO_ROOT/apps/web/.next/static" ]]; then
  mkdir -p "$WEB_OUT/apps/web/.next/static"
  node "$REPO_ROOT/windows/msix/dereference-copy.js" "$REPO_ROOT/apps/web/.next/static" "$WEB_OUT/apps/web/.next/static"
fi

if [[ -d "$REPO_ROOT/apps/web/public" ]]; then
  mkdir -p "$WEB_OUT/apps/web/public"
  node "$REPO_ROOT/windows/msix/dereference-copy.js" "$REPO_ROOT/apps/web/public" "$WEB_OUT/apps/web/public"
fi

# 4. Download & stage portable Node.js
NODE_TAR="$CACHE_DIR/node-v${NODE_VERSION}-${NODE_ARCH}.tar.gz"
if [[ ! -f "$NODE_TAR" ]]; then
  echo "-- Downloading Node.js v${NODE_VERSION} (${NODE_ARCH})"
  curl -fsSL "$NODE_URL" -o "$NODE_TAR"
fi
NODE_OUT="$OUT_DIR/node"
rm -rf "$NODE_OUT"
mkdir -p "$NODE_OUT"
tar -xzf "$NODE_TAR" -C "$NODE_OUT" --strip-components=1

# 5. Download & stage portable PostgreSQL 16
PG_TAR="$CACHE_DIR/postgresql-${POSTGRES_VERSION}-${PG_ARCH}.tar.gz"
if [[ ! -f "$PG_TAR" ]]; then
  echo "-- Downloading PostgreSQL ${POSTGRES_VERSION} (${PG_ARCH})"
  curl -fsSL "$PG_URL" -o "$PG_TAR"
fi
PG_OUT="$OUT_DIR/postgres"
rm -rf "$PG_OUT"
mkdir -p "$PG_OUT"
tar -xzf "$PG_TAR" -C "$PG_OUT"

# 6. Prune unnecessary files & verify payload
echo "-- Pruning unnecessary build-time files"
rm -rf \
  "$NODE_OUT/lib/node_modules" \
  "$NODE_OUT/include" \
  "$NODE_OUT/share" \
  "$NODE_OUT/bin/npm" \
  "$NODE_OUT/bin/npx" \
  "$NODE_OUT/bin/corepack" \
  "$PG_OUT/include" \
  "$PG_OUT/doc" \
  "$PG_OUT/share/locale" \
  "$PG_OUT/share/doc" \
  "$PG_OUT/share/man"

find "$OUT_DIR" \( -name "*.map" -o -name "*.d.ts" -o -name "*.d.mts" -o -name "*.d.cts" \) -type f -delete
find "$OUT_DIR" -type d \( -name "__tests__" -o -name ".cache" \) -exec rm -rf {} + 2>/dev/null || true

# Verify critical binaries and entrypoints
for req in \
  "$NODE_OUT/bin/node" \
  "$PG_OUT/bin/initdb" \
  "$PG_OUT/bin/pg_ctl" \
  "$PG_OUT/bin/psql" \
  "$PG_OUT/bin/pg_dump" \
  "$PG_OUT/bin/pg_restore" \
  "$BACKEND_OUT/dist/src/main.js" \
  "$BACKEND_OUT/node_modules/prisma/build/index.js" \
  "$WEB_OUT/apps/web/server.js"
do
  if [[ ! -e "$req" ]]; then
    echo "ERROR: Missing required runtime file: $req" >&2
    exit 1
  fi
done

echo "== macOS server staging complete =="
du -sh "$OUT_DIR"
