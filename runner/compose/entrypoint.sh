#!/usr/bin/env bash
# Entrypoint of the docker-compose.yml runners (run.sh does not use it), mounted as
# /compose-entrypoint.sh; it ends in the image's own /entrypoint.sh. The container is
# reused: its restart policy starts it again after every job. Each start, as root:
# wipe what the previous job left, fetch a single-use JIT registration with
# RUNNER_GITHUB_TOKEN, then hand over to entrypoint.sh without the token.
set -euo pipefail
: "${RUNNER_REPO:?}" "${RUNNER_NAME:?}" "${RUNNER_LABEL:?}"
export GH_TOKEN="${RUNNER_GITHUB_TOKEN:?RUNNER_GITHUB_TOKEN is not set}"
unset RUNNER_GITHUB_TOKEN
fail() { echo "$*" >&2; sleep 30; exit 1; }  # the sleep spaces out restarts

# First start: keep a root-owned copy of the untouched runner. Later starts: everything
# `runner` can write starts fresh from that copy.
if [[ ! -d /opt/actions-runner ]]; then
  cp -a /home/runner/actions-runner /opt/actions-runner
  chown -R root:root /opt/actions-runner
fi
find /home/runner /tmp /var/tmp -mindepth 1 -delete
cp -a /opt/actions-runner /home/runner/actions-runner
chown -R runner:runner /home/runner
cd /home/runner/actions-runner

# Serve private repositories only: on a public one any fork's pull request could run here.
[[ "$(gh api "repos/$RUNNER_REPO" --jq .private)" == true ]] \
  || fail "$RUNNER_REPO is not private (or not readable with the token): not serving it"
RUNNER_JITCONFIG="$(gh api -X POST "repos/$RUNNER_REPO/actions/runners/generate-jitconfig" \
  -f name="$RUNNER_NAME-$(date +%s)" -F runner_group_id=1 \
  -f 'labels[]=self-hosted' -f "labels[]=$RUNNER_LABEL" --jq .encoded_jit_config)" \
  || fail "could not get a runner registration for $RUNNER_REPO"
unset GH_TOKEN
export RUNNER_JITCONFIG
exec /entrypoint.sh
