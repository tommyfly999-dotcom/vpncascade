#!/usr/bin/env bash
# CI: рендер конфигов с фиктивными секретами + валидация (обёртка над render-dryrun.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
exec bash "$ROOT/tools/render-dryrun.sh"
