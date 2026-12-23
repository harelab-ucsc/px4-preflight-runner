#!/usr/bin/env bash
# Upload one ULog to a PX4 Flight Review server and print the plot URL.
#
# Inputs (environment):
#   ULOG         path to the .ulg file
#   SERVER_URL   base URL of the Flight Review server (https://host)
#   CASE         case name, used as the uploaded file name and in the description
#   DESCRIPTION  optional; defaults to a line naming the repo, case and run
#   REVIEW_USER, REVIEW_PASSWORD
#                optional; login for servers that protect uploads (HTTP basic auth)
#   GITHUB_ID    optional; "true" proves which repository this run belongs to with
#                an ID signed by GitHub, instead of a login. The job needs
#                `permissions: id-token: write`.
#
# The log is uploaded as type=personal, so it is reachable by its link but is
# not listed on the server's public browse page.
set -euo pipefail

: "${ULOG:?ULOG is required}"
: "${SERVER_URL:?SERVER_URL is required}"
CASE="${CASE:-flight}"

if [ ! -s "${ULOG}" ]; then
  echo "no ULog at ${ULOG}" >&2
  exit 1
fi

DESCRIPTION="${DESCRIPTION:-}"
if [ -z "${DESCRIPTION}" ]; then
  DESCRIPTION="${GITHUB_REPOSITORY:-local} · ${CASE}"
  if [ -n "${GITHUB_RUN_ID:-}" ]; then
    DESCRIPTION="${DESCRIPTION} · run ${GITHUB_RUN_ID}"
  fi
  if [ -n "${GITHUB_SHA:-}" ]; then
    DESCRIPTION="${DESCRIPTION} · ${GITHUB_SHA:0:7}"
  fi
fi

# curl's -F treats ';' and ',' in a path as option separators, so upload a
# copy with a known-safe name.
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
SAFE_NAME="$(printf '%s' "${CASE}" | tr -c 'A-Za-z0-9._-' '_')"
cp "${ULOG}" "${WORK}/${SAFE_NAME}.ulg"

# The login is passed to curl on stdin so it never shows up in a process list.
AUTH_CONFIG=""
if [ -n "${REVIEW_USER:-}" ]; then
  QUOTED="$(printf '%s:%s' "${REVIEW_USER}" "${REVIEW_PASSWORD:-}" | sed 's/[\\"]/\\&/g')"
  AUTH_CONFIG="user = \"${QUOTED}\""
fi

if [ "${GITHUB_ID:-}" = "true" ]; then
  if [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
    echo "no GitHub ID available: the job needs 'permissions: id-token: write' (never given to pull requests from forks)" >&2
    exit 1
  fi
  # The ID is only valid for this server and expires within minutes.
  ID="$(printf 'header = "Authorization: Bearer %s"\n' "${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" |
    curl --config - --fail --silent --show-error --retry 3 --max-time 30 \
      --get --data-urlencode "audience=${SERVER_URL%/}" "${ACTIONS_ID_TOKEN_REQUEST_URL}" |
    python3 -c 'import json, sys; print(json.load(sys.stdin)["value"])')"
  echo "::add-mask::${ID}" >&2
  AUTH_CONFIG="header = \"Authorization: Bearer ${ID}\""
fi

# source=CI tells Flight Review not to send e-mail; redirect=false makes it
# answer with {"url": ...} instead of a 302.
RESPONSE="$(printf '%s\n' "${AUTH_CONFIG}" | curl --config - --fail --silent --show-error \
  --retry 3 --retry-delay 5 --max-time 300 \
  --form-string "description=${DESCRIPTION}" \
  --form-string "email=" \
  --form-string "type=personal" \
  --form-string "source=CI" \
  --form-string "redirect=false" \
  -F "filearg=@${WORK}/${SAFE_NAME}.ulg" \
  "${SERVER_URL%/}/upload")"

URL="$(printf '%s' "${RESPONSE}" | python3 -c 'import json, sys; print(json.load(sys.stdin)["url"])')"

# The server answers with a path (/plot_app?log=...); make it a full link.
case "${URL}" in
  /*) URL="${SERVER_URL%/}${URL}" ;;
esac

echo "uploaded ${CASE}: ${URL}" >&2
echo "${URL}"
