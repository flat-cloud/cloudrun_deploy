#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
D=deploy_to_cloudrun.sh

DRY_RUN=true NON_INTERACTIVE=true SERVICE_NAME=my-api REGION=us-east1 run $D
check "documented dry run works" ok
check "dry run uses the environment" says "gcloud run deploy my-api --project=test-project --region=us-east1"
check "dry run changes nothing" not_called "<deploy>"
check "dry run saves nothing" test ! -e .cloudrun_deploy_my-api.conf

run $D api --yes
check "minimal deploy" ok
check "deploys from source by default" called "<--source=.>"
check "unset options are not sent" not_called "<--memory"
check "access is unchanged unless asked" not_called "allow-unauthenticated"
check "reports the URL" says https://api.run.app
check "saves settings" file_has .cloudrun_deploy_api.conf BUILD_MODE=source
check "removes the checkpoint" test -z "$(ls "$XDG_STATE_HOME/cloudrun_deploy")"
rm -f .cloudrun_deploy_*.conf

# shellcheck disable=SC2016 # the command substitution must stay literal
run $D api --yes --env 'MSG=it'\''s "$(touch pwned)" a,b' --env B=2 --memory=1Gi --public -- --cpu-boost
check "special characters" called '<--update-env-vars=^@@^MSG=it'\''s "$(touch pwned)" a,b@@B=2>'
check "values are never executed" test ! -e pwned
check "values are not displayed" silent_on pwned
check "values are not saved" file_lacks .cloudrun_deploy_api.conf pwned
check "--flag=value form" called "<--memory=1Gi>"
check "public" called "<--allow-unauthenticated>"
check "extra gcloud flags" called "<--cpu-boost>"

run $D api --yes --secret DB=db:latest --secret /run/key=key:3
check "secrets" called "<--update-secrets=DB=db:latest,/run/key=key:3>"
run $D api --yes --secret DB=db; check "secret without a version" fails
run $D --yes
check "one saved config is reused" called "<--memory=1Gi>"
run $D api --yes --memory 2Gi
check "flags win over the config" called "<--memory=2Gi>"

# shellcheck disable=SC2016
printf '%s\n' PROJECT_ID=old-project REGION=us-central1 SERVICE_NAME=old IMAGE_URL=gcr.io/p/old PORT=8080 MEMORY='$(touch pwned2)' \
    ALLOW_UNAUTH=--no-allow-unauthenticated DOCKERFILE_PATH=./Dockerfile BUILD_CONTEXT=. > v1.conf
run $D --config v1.conf --yes
check "config files are not executed" test ! -e pwned2
check "bad value in a config stops" fails
# shellcheck disable=SC2016
sed 's/^MEMORY=.*/MEMORY=512Mi/' v1.conf > v1ok.conf; echo 'FROM scratch' > Dockerfile
run $D --config v1ok.conf --yes
check "version 1 config works" ok
check "version 1 config keeps its project" called "<--project=old-project>"
check "version 1 config keeps access" called "<--no-allow-unauthenticated>"
check "builds for amd64" called "<--platform=linux/amd64>"
check "pushes to Artifact Registry" called "docker <push> <us-central1-docker.pkg.dev/old-project/cloud-run-apps/old:2"
rm -f .cloudrun_deploy_*.conf Dockerfile

run $D api --image r/p/x:1 --yes
check "existing image" called "<--image=r/p/x:1>"
check "existing image needs no build" not_called "docker"
rm -f .cloudrun_deploy_*.conf

run $D api --memory 8Gi --cpu 1 --yes
check "impossible resources stop early" fails
check "nothing deployed" not_called "<deploy>"

MOCK_FAIL="run deploy" run $D api --yes --env TOKEN=abc
check "failed deploy" fails
check "failed deploy gives a next step" says "logs api"
file=$(ls "$XDG_STATE_HOME"/cloudrun_deploy/*.checkpoint)
check "checkpoint is private" test "$(ls -l "$file" | cut -c1-10)" = "-rw-------"
run_with 'y\ny\n' $D
check "resume after a failure" called "<--update-env-vars=TOKEN=abc>"
rm -f .cloudrun_deploy_*.conf

MOCK_TRAFFIC='https://api.run.app|api-4|api-3|100' run $D api --yes
check "warns about pinned traffic" says "Traffic is pinned to api-3"
MOCK_FAIL="docker info" run $D api --docker --yes
check "Docker not running" says "not installed or not running"
rm -f .cloudrun_deploy_*.conf

# Answers: name, build mode, public, no resources, no variables, no advanced, edit memory, deploy.
run_with 'shop\n1\ny\nn\nn\nn\ne\n4\n2Gi\ny\n' $D
check "interactive deploy" called "<deploy> <shop>"
check "interactive edit" called "<--memory=2Gi>"
check "interactive public" called "<--allow-unauthenticated>"
rm -f .cloudrun_deploy_*.conf
run_with 'shop\n1\nn\nn\nn\nn\nn\n' $D
check "answering no deploys nothing" not_called "<deploy>"

stack() { rm -rf s; mkdir s; (cd s && eval "$1"); run $D --init-dockerfile --source s --yes; }
stack "echo '{\"scripts\":{\"start\":\"x\"}}' > package.json"; check "node" says "App type: node"
stack "echo '{\"scripts\":{\"build\":\"tsc\"}}' > package.json"; check "node build" file_has s/Dockerfile "npm run build"
stack "echo Flask==3 > requirements.txt; touch app.py"; check "flask module" file_has s/Dockerfile "0 app:app"
stack "echo fastapi==1 > requirements.txt; touch main.py"; check "fastapi" file_has s/Dockerfile "uvicorn main:app"
stack "echo Django > requirements.txt; mkdir shop; touch manage.py shop/wsgi.py"; check "django" file_has s/Dockerfile "shop.wsgi:application"
stack "touch go.mod"; check "go" says "App type: go"
stack "touch artisan composer.json package.json"; check "laravel" file_has s/Dockerfile artisan
stack "echo '<TargetFramework>net9.0</TargetFramework>' > My.App.csproj"; check "dotnet" file_has s/Dockerfile "dotnet My.App.dll"
check "dotnet version" file_has s/Dockerfile "sdk:9.0"
stack "touch index.html"; check "static" says "App type: static"
check "secrets stay out of images" file_has s/.dockerignore ".env.*"
stack "true"; check "unknown app stops" fails
finish
