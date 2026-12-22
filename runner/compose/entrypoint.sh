#!/usr/bin/env bash
# Entrypoint of the docker-compose.yml runners (run.sh does not use it), copied into the
# image as /compose-entrypoint.sh; it ends in the image's own /entrypoint.sh. The container is
# reused: its restart policy starts it again after every job. Each start, as root:
# wipe what the previous job left, fetch a single-use JIT registration with
# RUNNER_GITHUB_TOKEN, then hand over to entrypoint.sh without the token.
set -euo pipefail
: "${RUNNER_REPO:?}" "${RUNNER_NAME:?}" "${RUNNER_LABEL:?}"
export GH_TOKEN="${RUNNER_GITHUB_TOKEN:?RUNNER_GITHUB_TOKEN is not set}"
unset RUNNER_GITHUB_TOKEN
trap 'exit 143' TERM INT  # bash as PID 1 would ignore SIGTERM
fail() { echo "$*" >&2; sleep 30 & wait $!; exit 1; }  # the sleep spaces out restarts

# First start: keep a root-owned copy of the untouched runner (moved into place only when
# complete). Later starts: everything `runner` can write starts fresh from that copy.
if [[ ! -d /opt/actions-runner ]]; then
  rm -rf /opt/actions-runner.tmp
  cp -a /home/runner/actions-runner /opt/actions-runner.tmp
  chown -R root:root /opt/actions-runner.tmp
  mv /opt/actions-runner.tmp /opt/actions-runner
fi
find /home/runner /tmp /var/tmp /run/lock -mindepth 1 -delete
# A killed dockerd leaves its pid file; a reused PID would make the next one refuse to start.
rm -rf /run/docker.pid /run/docker /run/docker.sock /run/containerd
# Nothing outside /home/runner may stay `runner`'s (the image ships trivy owned by uid 1000).
find / -xdev -user runner ! -path '/home/runner*' -exec chown root:root {} +
# A package cache volume, where a service mounts one, stays the runner's between jobs.
[[ -d /cache/uv ]] && chown runner:runner /cache/uv
cp -a /opt/actions-runner /home/runner/actions-runner
chown -R runner:runner /home/runner
cd /home/runner/actions-runner

# Serve private repositories only: on a public one any fork's pull request could run here.
[[ "$(gh api "repos/$RUNNER_REPO" --jq .private)" == true ]] \
  || fail "$RUNNER_REPO is not private (or not readable with the token): not serving it"
RUNNER_JITCONFIG="$(gh api -X POST "repos/$RUNNER_REPO/actions/runners/generate-jitconfig" \
  -f name="$RUNNER_NAME-$(date +%s)-$RANDOM" -F runner_group_id=1 \
  -f 'labels[]=self-hosted' -f "labels[]=$RUNNER_LABEL" --jq .encoded_jit_config)" \
  || fail "could not get a runner registration for $RUNNER_REPO"
unset GH_TOKEN
export RUNNER_JITCONFIG
exec /entrypoint.sh
