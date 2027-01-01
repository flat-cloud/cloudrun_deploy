#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
M=manage_cloudrun.sh

run $M env api set A=1,2 B=3
check "env set merges" called "<--update-env-vars=^@@^A=1,2@@B=3>"
check "env set never replaces all variables" not_called "--set-env-vars"
run $M env api unset A B; check "env unset" called "<--remove-env-vars=A,B>"
run $M env api; check "env list hides values" silent_on "env.value"
check "env list" called "secretKeyRef"
run $M env api set nonsense; check "bad variable" fails

run $M logs api --since 2h --severity error
check "logs" called "<logs> <read> <api> <--limit=50> <--log-filter=severity>=ERROR>"
check "log time range is used" called "<--freshness=2h>"
run $M logs api --follow; check "follow logs" called "gcloud <beta> <run> <services> <logs> <tail> <api>"
run $M logs api --since yesterday; check "bad time range" fails

run $M scale api --memory 1Gi; check "scale" called "<update> <api> <--memory=1Gi> <--project"
run_with '\n\n\n\n\n\n' $M scale api; check "scale without answers changes nothing" not_called "<update>"

run $M rollback api --yes
check "rollback skips revisions that are newer or not ready" called "<--to-revisions=api-1=100>"
check "rollback explains pinned traffic" says "traffic api --latest"
run $M rollback api api-2 --yes; check "rollback to a named revision" called "<--to-revisions=api-2=100>"
run_with 'n\napi-2\n' $M rollback api; check "choose another revision" called "<--to-revisions=api-2=100>"
run $M traffic api --latest; check "traffic latest" called "<--to-latest>"
run $M traffic api a-1=50 a-2=50; check "traffic split" called "<--to-revisions=a-1=50,a-2=50>"

run $M access api private; check "private removes public access" called "<--member=allUsers>"
MOCK_FAIL="remove-iam" run $M access api private
check "failed lock-down is not reported as success" fails
check "failed lock-down message" silent_on "needs a login"
MOCK_MEMBER=user:a@b.c run $M access api private; check "already private" not_called "remove-iam"

run $M test api health; check "test path" called "<https://api.run.app/health>"
MOCK_HTTP="403 0.1" run $M test api
check "private service is tried with a token" called "<-H> <@->"
check "token stays out of arguments" not_called SECRET-TOKEN
MOCK_HTTP="500 0.1" run $M test api; check "HTTP 500 fails" fails
run $M test api --debug; check "token stays out of debug output" silent_on SECRET-TOKEN
run $M metrics api; check "metrics" says "2xx: 7"

run $M cleanup api --keep 2 --yes
check "cleanup deletes old images" called "<europe-west1-docker.pkg.dev/test-project/apps/api@sha256:aaa>"
check "cleanup keeps the newest" not_called "@sha256:ddd"
check "cleanup keeps the image in use" not_called "@sha256:ccc"
run $M cleanup api --keep 2; check "cleanup needs consent" not_called "<delete>"

run $M delete api; check "delete needs consent" not_called "<delete>"
run_with 'y\n' $M delete api; check "delete after yes" called "<delete> <api>"
run $M export api; check "export can be restored" called "<--format=export>"
run $M delete api --dry-run --yes; check "dry run delete" not_called "<delete>"
check "dry run does not claim success" silent_on "[SUCCESS]"
run $M nonsense; check "unknown command" fails

# Menu: choose service 1 (api), look at a failing status, then roll on and exit.
MOCK_FAIL="services describe" run_with '3\n1\n18\n' $M
check "menu survives a failing action" says "back in the menu"
check "menu exits cleanly" ok
run_with '2\n' $M; check "menu ends at end of input" ok
finish
