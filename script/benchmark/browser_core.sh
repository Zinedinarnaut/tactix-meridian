#!/bin/bash
# Synthetic in-process comparisons. No launch of the installed app or network sync.
set -euo pipefail
cd "$(dirname "$0")/../.."
export ATLAS_CORE_BENCHMARK=1
exec ./script/atlas_swift.sh test -c release -j 4 --no-parallel \
    --filter 'HistoryCoreTests|VisitMergeCoreTests|SyncCoreTests|TabCoreTests|BookmarkCoreTests|DownloadCoreTests|SessionCoreTests'
