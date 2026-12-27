#!/usr/bin/env bash
#
# Start the local AWS mock that the plan and apply jobs run against.
#
# moto, not LocalStack: since image 2026.3.0 LocalStack refuses to start
# without an auth token tied to an account, so it is no longer a zero-cost,
# no-account option. moto needs no account, no token and no Docker, and it
# serves the few APIs this tree touches.
#
# Started with nohup so it is still there for the next workflow step.
set -euo pipefail

port="${1:-4566}"
version="${MOTO_VERSION:-5.2.7}"

python3 -m pip install --quiet "moto[server]==${version}"

nohup python3 -m moto.server -p "$port" > /tmp/moto.log 2>&1 &

for attempt in $(seq 1 30); do
  if curl -s -o /dev/null "http://localhost:${port}/"; then
    echo "the mock endpoint answered on port ${port} after $((attempt * 2))s"
    exit 0
  fi
  sleep 2
done

echo "the mock endpoint did not answer within 60s:" >&2
cat /tmp/moto.log >&2
exit 1
