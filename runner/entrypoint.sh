#!/usr/bin/env bash
# One job per container: the JIT config is single-use.
set -euo pipefail
cfg="${RUNNER_JITCONFIG:?RUNNER_JITCONFIG is not set}"
unset RUNNER_JITCONFIG
exec ./run.sh --jitconfig "$cfg"
