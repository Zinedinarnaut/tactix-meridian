#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec ./script/atlas_circuit.sh --demo
