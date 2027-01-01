# Shared test setup: a temporary app folder and fake gcloud, docker, curl and gh
# commands that record how they were called. No test touches Google Cloud.
# shellcheck shell=bash

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASH_BIN=${BASH_BIN:-bash}  # set to another bash to test compatibility
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/app" "$WORK/home"
export CALLS="$WORK/calls" HOME="$WORK/home" XDG_STATE_HOME="$WORK/state" NO_COLOR=1
export PATH="$WORK/bin:$PATH"
unset PROJECT_ID REGION SERVICE_NAME DRY_RUN NON_INTERACTIVE ASSUME_YES PORT MEMORY CPU DOCKER_CONFIG

cat > "$WORK/bin/gcloud" <<'MOCK'
#!/bin/bash
name=$(basename "$0")
{ printf '%s' "$name"; printf ' <%s>' "$@"; echo; } >> "$CALLS"
if [[ -n "${MOCK_FAIL:-}" && "$name $*" =~ $MOCK_FAIL ]]; then echo "mock failure" >&2; exit 1; fi
case "$name $*" in
    "gcloud config list"*) echo "${MOCK_CONFIG-dev@example.com|test-project|europe-west1}" ;;
    "gcloud services list"*) printf '%s\n' run.googleapis.com cloudbuild.googleapis.com ${MOCK_ALL_APIS:+artifactregistry.googleapis.com} ;;
    "gcloud projects describe"*) echo 4242 ;;
    "gcloud billing projects describe"*) echo "${MOCK_BILLING:-True}" ;;
    "gcloud auth print-"*) echo SECRET-TOKEN ;;
    "gcloud builds get-default"*) echo projects/x/serviceAccounts/4242-compute@developer.gserviceaccount.com ;;
    "gcloud run services list"*) printf '%s\n' api web ;;
    *"describe"*"latestReadyRevisionName"*) printf '%s\n' "${MOCK_TRAFFIC:-https://api.run.app|api-3|api-3|100}" ;;
    *"describe"*"status.traffic.percent"*) printf '%s\n' 'api-3|100' 'api-1|' ;;
    *"describe"*"status.url"*) echo https://api.run.app ;;
    *"describe"*"containers[0].image"*) echo europe-west1-docker.pkg.dev/test-project/apps/api:v3 ;;
    *"describe"*"--format=export"*) echo "kind: Service" ;;
    *"revisions list"*"status.imageDigest"*) printf '%s\n' 'api-3|x/api@sha256:ccc' 'api-2|x/api@sha256:bbb' ;;
    *"revisions list"*"conditions"*) printf '%s\n' 'api-4|False' 'api-3|True' 'api-2|False' 'api-1|True' ;;
    *"get-iam-policy"*) printf '%s\n' "roles/run.invoker ${MOCK_MEMBER:-allUsers}" ;;
    *"images list"*) printf '%s\n' sha256:eee sha256:ddd sha256:ccc sha256:bbb sha256:aaa ;;
    "curl"*timeSeries*) cat >/dev/null; echo '{"timeSeries":[{"metric":{"labels":{"response_code_class":"2xx","state":"active"}},"points":[{"value":{"int64Value":"7"}}]}]}' ;;
    "curl"*) [[ "$*" != *"@-"* ]] || cat >/dev/null; printf '%s' "${MOCK_HTTP:-200 0.12}" ;;
esac
MOCK
chmod +x "$WORK/bin/gcloud"
for name in docker curl gh; do ln -s gcloud "$WORK/bin/$name"; done

cd "$WORK/app" || exit 1
TESTS=0 FAILED=0

# run SCRIPT args...: run with no input. Sets OUT (stdout and stderr) and CODE.
run() { run_with "" "$@"; }
# run_with "answers" SCRIPT args...: run with typed answers.
run_with() {
    local input=$1 script=$2
    shift 2
    : > "$CALLS"
    CODE=0
    OUT=$(printf '%b' "$input" | "$BASH_BIN" "$ROOT/$script" "$@" 2>&1) || CODE=$?
}
check() { # description command...
    local name=$1
    shift
    TESTS=$((TESTS + 1))
    if ! "$@"; then
        FAILED=$((FAILED + 1))
        echo "FAIL $(basename "$0"): $name"
        printf '%s\n' "--- exit $CODE" "$OUT" "--- calls" "$(cat "$CALLS")" | sed 's/^/    /' | tail -n 30
    fi
}
ok()         { [[ $CODE -eq 0 ]]; }
fails()      { [[ $CODE -ne 0 ]]; }
says()       { [[ "$OUT" == *"$1"* ]]; }
silent_on()  { [[ "$OUT" != *"$1"* ]]; }
called()     { grep -qF -- "$1" "$CALLS"; }
not_called() { ! grep -qF -- "$1" "$CALLS"; }
file_has()   { grep -qF -- "$2" "$1"; }
file_lacks() { ! grep -qF -- "$2" "$1"; }
finish()     { echo "$(basename "$0"): $((TESTS - FAILED))/$TESTS passed"; [[ $FAILED -eq 0 ]]; }
