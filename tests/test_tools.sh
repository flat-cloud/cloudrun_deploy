#!/bin/bash
# shellcheck disable=SC2034 # lib.sh reads CODE
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

run cloudrun help; check "help" says "cloudrun deploy --help"
run cloudrun version; check "version is in the changelog" file_has "$ROOT/CHANGELOG.md" "## $OUT"
run cloudrun nonsense; check "unknown command" fails
run cloudrun url api; check "url prints only the URL" test "$OUT" = https://api.run.app
ln -s "$ROOT/cloudrun" link
CODE=0
OUT=$("$BASH_BIN" ./link url api 2>&1) || CODE=$?
check "works through a symlink" test "$OUT" = https://api.run.app
for name in deploy logs ci setup; do run cloudrun $name --help; check "$name --help" ok; done

MOCK_ALL_APIS=1 run cloudrun doctor; check "doctor passes" ok
check "doctor changes nothing" not_called "<enable>"
check "doctor reports billing" says "Billing is on"
MOCK_ALL_APIS=1 MOCK_BILLING=False run cloudrun doctor; check "doctor fails when billing is off" fails
check "doctor links to the billing page" says "billing/linkedaccount?project=test-project"
MOCK_ALL_APIS=1 MOCK_FAIL="billing projects" run cloudrun doctor; check "unreadable billing is only a warning" ok
check "unreadable billing is reported" says "Cannot read the billing status"
run cloudrun doctor; check "doctor finds a missing API" says "artifactregistry.googleapis.com"
check "doctor fails then" fails
MOCK_CONFIG='||' run cloudrun doctor; check "doctor finds a missing login" says "gcloud auth login"
run cloudrun setup --yes; check "setup enables all APIs in one call" called "<services> <enable> <artifactregistry.googleapis.com>"
MOCK_ALL_APIS=1 run_with '\n' cloudrun start; check "start deploys" called "<run> <deploy>"

MOCK_FAIL="providers describe" run cloudrun ci github --service api --github Me/shop --branch main --yes
W=.github/workflows/deploy-to-cloudrun.yml
check "workflow setup" ok
check "workflow has no stray backslashes" file_lacks $W '\$'
check "workflow deploys one branch only" file_has $W "branches: [main]"
check "workflow has no pull request trigger" file_lacks $W pull_request
check "workflow is filled in" file_lacks $W __
check "login is limited to the owner" called "<--attribute-condition=assertion.repository_owner == 'Me'>"
check "login is limited to the repository" called "attribute.repository/Me/shop>"
check "secrets are saved" called "gh <secret> <set> <WIF_PROVIDER>"
run cloudrun ci cloudbuild --service api --files-only --yes
check "Cloud Build file" file_has cloudbuild.yaml "_SERVICE: api"
check "files only" not_called "<enable>"
echo mine > Makefile; run cloudrun ci makefile --service api
check "existing Makefile is kept" file_has Makefile mine
run cloudrun ci makefile --service api --yes; check "Makefile" file_has Makefile "SERVICE  ?= api"
check "Makefile backup" file_has Makefile.bak mine

if "$BASH_BIN" -c 'true' && python3 -c 'import yaml' 2>/dev/null; then
    for template in "$ROOT"/templates/*.y*ml "$ROOT"/.github/workflows/*.yml; do
        check "$(basename "$template") is valid YAML" python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1]))' "$template"
    done
fi

run cloudrun examples all; check "examples" ok
run cloudrun examples go; check "examples are never overwritten" fails

run cloudrun helper estimate_cost 1000000 200 512 1; check "cost estimate" says '$5.45'
run cloudrun helper generate_service_name x; check "random name" ok
run cloudrun helper rm -rf x; check "only helpers can be called" fails
run_with 'hunter2' cloudrun helper create_secret db; check "secret from stdin" called "<create> <db>"
run cloudrun helper cleanup_old_revisions api 1; check "serving revisions are kept" not_called "<delete> <api-3"
OUT=$("$BASH_BIN" --norc -ic "source '$ROOT/cloudrun_helpers.sh'; false; echo survived" 2>/dev/null); check "sourcing does not close the shell" says survived
finish
