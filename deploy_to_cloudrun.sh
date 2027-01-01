#!/bin/bash

################################################################################
# Build an application and deploy it to Cloud Run.
################################################################################

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
    cat <<'HELP'
Build and deploy an app to Cloud Run.

Usage: cloudrun deploy [service] [options] [-- extra "gcloud run deploy" flags]

Run it without options in your app's folder to answer a few questions.
Settings that you do not give keep their current value on the service.

Build (choose one):
  --source DIR           Cloud Build builds this folder (default: current folder)
  --docker               Build with local Docker, push to Artifact Registry
  --image URL            Deploy an image that already exists
  --dockerfile FILE      Dockerfile for --docker (default: <context>/Dockerfile)
  --context DIR          Build context for --docker (default: current folder)
  --build-arg KEY=VALUE  Build argument for --docker (repeatable)
  --repo NAME            Artifact Registry repository (default: cloud-run-apps)

Service:
  --public | --private   Allow or refuse requests without login
  --port N               Port your app listens on
  --memory SIZE          For example 512Mi or 2Gi
  --cpu N                1, 2, 4, 6, 8 or a fraction
  --concurrency N        Requests per instance at the same time
  --min N, --max N       Instance limits
  --timeout SECONDS      Request timeout, up to 3600
  --env KEY=VALUE        Environment variable (repeatable)
  --env-file FILE        Read environment variables from a .env file
  --secret ENV=NAME:VER  Secret Manager value (repeatable)
  --cloudsql INSTANCE    PROJECT:REGION:INSTANCE
  --vpc-connector NAME   --vpc-egress all-traffic|private-ranges-only
  --ingress VALUE        all, internal, internal-and-cloud-load-balancing
  --exec-env gen1|gen2   Execution environment
  --service-account SA   Identity that the service runs as
  --labels K=V,K=V       Resource labels

Release:
  --no-traffic           Deploy without sending traffic to the new revision
  --tag NAME             Give the revision its own URL (for example canary)
  --revision-suffix TXT  Name the revision

General:
  --config FILE          Load saved settings
  --init-dockerfile      Write a Dockerfile for this app and stop
  --project ID, --region NAME, --yes, --dry-run, --debug, --help

Examples:
  cloudrun deploy
  cloudrun deploy my-api --public --yes
  cloudrun deploy my-api --no-traffic --tag canary
  cloudrun deploy my-api --dry-run -- --cpu-boost
HELP
}

# Settings saved for the next deployment, and settings that fit one run only.
SAVED_KEYS="PROJECT_ID REGION SERVICE_NAME BUILD_MODE SOURCE_PATH IMAGE_URL DOCKERFILE_PATH BUILD_CONTEXT AR_REPO
    PORT MEMORY CPU CONCURRENCY MIN_INSTANCES MAX_INSTANCES TIMEOUT PUBLIC ENV_FILE SECRETS CLOUDSQL
    VPC_CONNECTOR VPC_EGRESS INGRESS EXEC_ENV SERVICE_ACCOUNT LABELS"
RUN_KEYS="REV_TAG REV_SUFFIX NO_TRAFFIC"
SAVED_KEYS=$(echo $SAVED_KEYS)  # one line, single spaces

for key in $SAVED_KEYS $RUN_KEYS; do
    [[ -n "${!key:-}" ]] || printf -v "$key" '%s' ""
done
ENV_VARS=() BUILD_ARGS=() EXTRA_ARGS=()
CONFIG_FILE=${CONFIG_FILE:-}
INIT_DOCKERFILE=false
CONFIG_LOADED=false

# The checkpoint can hold env values, so it stays out of the app folder, where a
# build would copy it into the image.
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/cloudrun_deploy"
CHECKPOINT_FILE="$STATE_DIR/$(pwd | cksum | cut -d' ' -f1).checkpoint"

parse_args() {
    while (( $# )); do
        [[ "$1" != --*=* ]] || set -- "${1%%=*}" "${1#*=}" "${@:2}"
        if parse_common_flag "$@"; then shift "$SHIFT"; continue; fi
        case $1 in
            --help|-h)         usage; exit 0 ;;
            --)                shift; EXTRA_ARGS=("$@"); return 0 ;;
            --docker)          BUILD_MODE=docker; shift; continue ;;
            --public)          PUBLIC=true; shift; continue ;;
            --private)         PUBLIC=false; shift; continue ;;
            --no-traffic)      NO_TRAFFIC=true; shift; continue ;;
            --init-dockerfile) INIT_DOCKERFILE=true; shift; continue ;;
            -*) ;;
            *)                 SERVICE_NAME=$1; shift; continue ;;
        esac
        [[ -n "${2:-}" ]] || die "Unknown option, or missing value: $1 (see --help)"
        case $1 in
            --service)         SERVICE_NAME=$2 ;;
            --source)          BUILD_MODE=source SOURCE_PATH=$2 ;;
            --image)           BUILD_MODE=image IMAGE_URL=$2 ;;
            --dockerfile)      BUILD_MODE=docker DOCKERFILE_PATH=$2 ;;
            --context)         BUILD_MODE=docker BUILD_CONTEXT=$2 ;;
            --build-arg)       BUILD_ARGS+=("--build-arg=$2") ;;
            --repo)            AR_REPO=$2 ;;
            --port)            PORT=$2 ;;
            --memory)          MEMORY=$2 ;;
            --cpu)             CPU=$2 ;;
            --concurrency)     CONCURRENCY=$2 ;;
            --min)             MIN_INSTANCES=$2 ;;
            --max)             MAX_INSTANCES=$2 ;;
            --timeout)         TIMEOUT=$2 ;;
            --env)             valid_env_var "$2" || exit 1; ENV_VARS+=("$2") ;;
            --env-file)        ENV_FILE=$2 ;;
            --secret)          valid_secret "$2" || exit 1; SECRETS="${SECRETS:+$SECRETS,}$2" ;;
            --cloudsql)        CLOUDSQL=$2 ;;
            --vpc-connector)   VPC_CONNECTOR=$2 ;;
            --vpc-egress)      VPC_EGRESS=$2 ;;
            --ingress)         INGRESS=$2 ;;
            --exec-env)        EXEC_ENV=$2 ;;
            --service-account) SERVICE_ACCOUNT=$2 ;;
            --labels)          LABELS=$2 ;;
            --tag)             REV_TAG=$2 ;;
            --revision-suffix) REV_SUFFIX=$2 ;;
            --config)          CONFIG_FILE=$2 ;;
            *) die "Unknown option: $1 (see --help)" ;;
        esac
        shift 2
    done
}

# --- Saved settings -----------------------------------------------------------

# Read KEY=value lines. The file is data: nothing in it is executed. Flags and
# environment variables win over the file.
load_config() {
    local line key value
    [[ -f "$1" ]] || die "Config file not found: $1"
    log_info "Using settings from $1"
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" == [A-Z]*=* ]] || continue
        key=${line%%=*} value=${line#*=}
        case $key in
            ENV_VAR) ENV_VARS+=("$value"); continue ;;
            BUILD_ARG) BUILD_ARGS+=("--build-arg=$value"); continue ;;
            ALLOW_UNAUTH)  # version 1 files
                key=PUBLIC
                if [[ "$value" == --allow* ]]; then value=true; else value=false; fi ;;
        esac
        [[ " $SAVED_KEYS $RUN_KEYS " == *" $key "* ]] || continue
        [[ -n "${!key}" ]] || printf -v "$key" '%s' "$value"
    done < "$1"
    # Version 1 files name a Dockerfile but have no build mode.
    [[ -n "$BUILD_MODE" || -z "$DOCKERFILE_PATH" ]] || BUILD_MODE=docker
    CONFIG_LOADED=true
}

print_settings() {
    local key
    for key in "$@"; do
        [[ -z "${!key}" ]] || printf '%s=%s\n' "$key" "${!key}"
    done
}

save_config() {
    local file=".cloudrun_deploy_${SERVICE_NAME}.conf"
    [[ "$DRY_RUN" != true ]] || return 0
    [[ "$BUILD_MODE" == image ]] || IMAGE_URL=""  # a new build gets a new tag
    {
        echo "# Cloud Run settings for $SERVICE_NAME, used by the next 'cloudrun deploy'."
        # shellcheck disable=SC2086 # the key list is split on purpose
        print_settings $SAVED_KEYS
    } > "$file"
    log_info "Settings saved to $file"
}

save_checkpoint() {
    local item
    [[ "$DRY_RUN" != true ]] || return 0
    mkdir -p "$STATE_DIR"
    (
        umask 077
        {
            # shellcheck disable=SC2086 # the key list is split on purpose
            print_settings $SAVED_KEYS $RUN_KEYS
            for item in ${ENV_VARS[@]+"${ENV_VARS[@]}"}; do printf 'ENV_VAR=%s\n' "$item"; done
            for item in ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}; do printf 'BUILD_ARG=%s\n' "${item#--build-arg=}"; done
        } > "$CHECKPOINT_FILE"
    )
}

# Find earlier settings: an explicit file, an unfinished run, or a saved config.
find_settings() {
    local file pick files=()
    if [[ -n "$CONFIG_FILE" ]]; then load_config "$CONFIG_FILE"; return; fi

    if [[ -n "$SERVICE_NAME" ]]; then
        file=".cloudrun_deploy_${SERVICE_NAME}.conf"
        [[ ! -f "$file" ]] || load_config "$file"
        return 0
    fi

    if [[ "$NON_INTERACTIVE" != true && -n "$(find "$CHECKPOINT_FILE" -mmin -1440 2>/dev/null)" ]]; then
        file=$(sed -n 's/^SERVICE_NAME=//p' "$CHECKPOINT_FILE")
        if confirm "The last deployment of '$file' did not finish. Continue with its settings?" y; then
            load_config "$CHECKPOINT_FILE"
            return
        fi
        rm -f "$CHECKPOINT_FILE"
    fi

    for file in .cloudrun_deploy_*.conf; do [[ ! -f "$file" ]] || files+=("$file"); done
    (( ${#files[@]} )) || return 0
    if [[ "$NON_INTERACTIVE" == true ]]; then
        (( ${#files[@]} == 1 )) || die "Several saved services here. Name one: cloudrun deploy SERVICE"
        load_config "${files[0]}"
    elif choose pick "Saved settings" "${files[@]}" "New deployment" && [[ "$pick" != "New deployment" ]]; then
        load_config "$pick"
    fi
}

# --- Dockerfile ---------------------------------------------------------------

detect_stack() {
    local dir=$1
    if   [[ -f "$dir/artisan" ]]; then echo laravel
    elif [[ -f "$dir/Gemfile" ]]; then echo ruby
    elif [[ -f "$dir/package.json" ]]; then
        if grep -q '"build"[[:space:]]*:' "$dir/package.json"; then echo node-build; else echo node; fi
    elif [[ -f "$dir/requirements.txt" ]]; then
        if grep -qiE '^(fastapi|starlette)' "$dir/requirements.txt"; then echo python-asgi; else echo python; fi
    elif [[ -f "$dir/go.mod" ]]; then echo go
    elif [[ -f "$dir/pom.xml" ]]; then echo java
    elif compgen -G "$dir/*.csproj" >/dev/null; then echo dotnet
    elif [[ -f "$dir/composer.json" || -f "$dir/index.php" ]]; then echo php
    elif [[ -f "$dir/index.html" ]]; then echo static
    fi
}

generate_dockerfile() {
    local dir=$1 stack app="" dotnet="" file
    stack=$(detect_stack "$dir")
    if [[ -z "$stack" ]]; then
        [[ "$NON_INTERACTIVE" != true ]] || die "Cannot tell what kind of app is in $dir. Add a Dockerfile."
        choose stack "What kind of app is this?" node node-build python python-asgi go java dotnet ruby php laravel static \
            || die "No app type chosen"
    fi
    log_info "App type: $stack"
    case $stack in
        python*)
            app=main:app
            for file in main app server wsgi asgi job; do
                if [[ -f "$dir/$file.py" ]]; then app=$file:app; break; fi
            done
            if [[ -f "$dir/manage.py" ]]; then
                for file in "$dir"/*/wsgi.py; do
                    [[ ! -f "$file" ]] || app="$(basename "$(dirname "$file")").wsgi:application"
                done
            fi ;;
        dotnet)
            file=$(compgen -G "$dir/*.csproj" | head -n 1)
            [[ -n "$file" ]] || die "No .csproj file in $dir"
            app=$(basename "$file" .csproj)
            dotnet=$(sed -nE 's/.*<TargetFramework>net([0-9]+\.[0-9]+).*/\1/p' "$file" | head -n 1) ;;
    esac
    render_template "$stack.Dockerfile" "APP=$app" "DOTNET=${dotnet:-10.0}" | write_file "$dir/Dockerfile"
    if [[ ! -f "$dir/.dockerignore" ]]; then
        { render_template dockerignore; [[ "$stack" != laravel ]] || echo vendor; } | write_file "$dir/.dockerignore"
    fi
}

# --- Questions ----------------------------------------------------------------

ask_list() { # validator prompt: reads valid lines into LIST
    local item
    LIST=()
    while true; do
        read_input item "$2 (Enter to finish): "
        [[ -n "$item" ]] || break
        ! "$1" "$item" || LIST+=("$item")
    done
}

ask_settings() {
    local mode LIST
    ask SERVICE_NAME "Service name" "$(default_service_name)" valid_service_name

    if [[ -z "$BUILD_MODE" && -n "$IMAGE_URL" ]]; then BUILD_MODE=image; fi
    if [[ -z "$BUILD_MODE" ]]; then
        mode="Cloud Build"
        [[ "$NON_INTERACTIVE" == true ]] || choose mode "How do you want to build?" \
            "Cloud Build (recommended, no local Docker needed)" "Local Docker" "No build, use an existing image" || true
        case $mode in
            Local*) BUILD_MODE=docker ;;
            No*)    BUILD_MODE=image; ask IMAGE_URL "Image URL" ;;
            *)      BUILD_MODE=source ;;
        esac
    fi

    [[ "$CONFIG_LOADED" != true && "$NON_INTERACTIVE" != true ]] || return 0

    if [[ -z "$PUBLIC" ]]; then
        if confirm "Let anyone on the internet call this service without login?" n; then PUBLIC=true; else PUBLIC=false; fi
    fi
    if confirm "Change port, memory, CPU or scaling? (the defaults fit most apps)" n; then
        log_info "Press Enter to keep the current value or the Cloud Run default."
        ask PORT          "Port your app listens on (default 8080)" "" valid_port
        ask MEMORY        "Memory (default 512Mi)" "" valid_memory
        ask CPU           "CPU (default 1)" "" valid_cpu
        ask CONCURRENCY   "Requests per instance at the same time (default 80)" "" valid_concurrency
        ask MIN_INSTANCES "Minimum instances (default 0, more costs money when idle)" "" valid_instances
        ask MAX_INSTANCES "Maximum instances" "" valid_instances
        ask TIMEOUT       "Request timeout in seconds (default 300)" "" valid_timeout
    fi
    if confirm "Add environment variables, secrets or a database?" n; then
        ask ENV_FILE "Path to a .env file (Enter to skip)" ""
        ask_list valid_env_var "Variable KEY=VALUE"
        ENV_VARS+=(${LIST[@]+"${LIST[@]}"})
        ask_list valid_secret "Secret ENV_NAME=SECRET_NAME:latest"
        [[ ${#LIST[@]} -eq 0 ]] || SECRETS="${SECRETS:+$SECRETS,}$(IFS=,; echo "${LIST[*]}")"
        ask CLOUDSQL "Cloud SQL instance PROJECT:REGION:INSTANCE (Enter to skip)" ""
    fi
    if confirm "Set advanced options (network, identity, labels, canary)?" n; then
        ask INGRESS "Ingress: all, internal, internal-and-cloud-load-balancing" ""
        ask VPC_CONNECTOR "VPC connector name" ""
        [[ -z "$VPC_CONNECTOR" ]] || ask VPC_EGRESS "VPC egress: all-traffic, private-ranges-only" ""
        ask EXEC_ENV "Execution environment: gen1, gen2" ""
        ask SERVICE_ACCOUNT "Service account email" ""
        ask LABELS "Labels key=value,key=value" ""
        ask REV_TAG "URL tag for this revision, for example canary" ""
        if [[ -z "$NO_TRAFFIC" ]] && confirm "Deploy without sending traffic to it?" n; then NO_TRAFFIC=true; fi
    fi
}

validate_settings() {
    valid_service_name "$SERVICE_NAME" &&
    { [[ -z "$PORT" ]]          || valid_port "$PORT"; } &&
    { [[ -z "$MEMORY" ]]        || valid_memory "$MEMORY"; } &&
    { [[ -z "$CPU" ]]           || valid_cpu "$CPU"; } &&
    { [[ -z "$CONCURRENCY" ]]   || valid_concurrency "$CONCURRENCY"; } &&
    { [[ -z "$MIN_INSTANCES" ]] || valid_instances "$MIN_INSTANCES"; } &&
    { [[ -z "$MAX_INSTANCES" ]] || valid_instances "$MAX_INSTANCES"; } &&
    { [[ -z "$TIMEOUT" ]]       || valid_timeout "$TIMEOUT"; } &&
    valid_resources "$MEMORY" "$CPU" "$CONCURRENCY" "$EXEC_ENV" "$MIN_INSTANCES" "$MAX_INSTANCES"
}

show_summary() {
    local build access
    case $BUILD_MODE in
        source) build="Cloud Build from ${SOURCE_PATH:-.}" ;;
        docker) build="local Docker, pushed to repository ${AR_REPO:-cloud-run-apps}" ;;
        image)  build="none, image $IMAGE_URL" ;;
        *) die "Unknown BUILD_MODE '$BUILD_MODE': use source, docker or image" ;;
    esac
    case $PUBLIC in
        true)  access="public (no login)" ;;
        false) access="private (login needed)" ;;
        *)     access="unchanged (new services are private)" ;;
    esac
    printf '\n%s\n' "${BOLD}Ready to deploy${NC}"
    printf '  %-10s %s\n' Service "$SERVICE_NAME" Project "$PROJECT_ID" Region "$REGION" Build "$build" Access "$access"
    # shellcheck disable=SC2046 # one setting per word is fine for display
    print_settings PORT MEMORY CPU CONCURRENCY MIN_INSTANCES MAX_INSTANCES TIMEOUT SECRETS CLOUDSQL VPC_CONNECTOR \
        VPC_EGRESS INGRESS EXEC_ENV SERVICE_ACCOUNT LABELS REV_TAG REV_SUFFIX NO_TRAFFIC | sed 's/^/  /'
    (( ${#ENV_VARS[@]} == 0 )) || echo "  Variables  $(printf '%s\n' "${ENV_VARS[@]}" | sed 's/=.*//' | paste -sd' ' -)"
    echo
}

review_settings() {
    local answer field old
    while true; do
        show_summary
        if [[ "$NON_INTERACTIVE" == true ]]; then
            validate_settings || { EXPLAINED=true; exit 1; }
            return 0
        fi
        answer=""
        if validate_settings; then
            read_input answer "Deploy now? [Y]es, [n]o, [e]dit: "
        else
            read_input answer "Fix this first. [e]dit or [n]o: "
            [[ "$answer" == [Nn]* ]] || answer=e
        fi
        case $answer in
            [Nn]*) log_info "Nothing was deployed."; exit 0 ;;
            [Ee]*)
                choose field "Which setting?" SERVICE_NAME REGION PORT MEMORY CPU CONCURRENCY MIN_INSTANCES \
                    MAX_INSTANCES TIMEOUT EXEC_ENV INGRESS || die "No setting chosen"
                old=${!field}
                printf -v "$field" '%s' ""
                ask "$field" "$field" "$old" ;;
            *) return 0 ;;
        esac
    done
}

# --- Build and deploy ---------------------------------------------------------

prepare_build() {
    local dir
    case $BUILD_MODE in
        source)
            dir=${SOURCE_PATH:=.}
            [[ -d "$dir" ]] || die "Source folder not found: $dir"
            [[ ! -f "$dir/Dockerfile" && ! -f "$dir/Procfile" ]] || return 0
            # Buildpacks cannot start these two without help.
            case $(detect_stack "$dir") in
                static|python-asgi)
                    log_info "This type of app needs a Dockerfile for Cloud Build."
                    ! confirm "Create one?" y || generate_dockerfile "$dir" ;;
            esac ;;
        docker)
            dir=${BUILD_CONTEXT:=.}
            [[ -d "$dir" ]] || die "Build context not found: $dir"
            docker info >/dev/null 2>&1 \
                || die "Docker is not installed or not running. Start it, or use --source . to build in the cloud."
            if [[ ! -f "${DOCKERFILE_PATH:-$dir/Dockerfile}" ]]; then
                [[ -z "$DOCKERFILE_PATH" || "$DOCKERFILE_PATH" == ./Dockerfile ]] || die "Dockerfile not found: $DOCKERFILE_PATH"
                confirm "There is no Dockerfile in '$dir'. Create one for this app?" y || die "A local Docker build needs a Dockerfile"
                generate_dockerfile "$dir"
            fi ;;
    esac
}

build_with_docker() {
    local host="$REGION-docker.pkg.dev" tag
    AR_REPO=${AR_REPO:-cloud-run-apps}
    tag=$(date -u +%Y%m%d-%H%M%S)
    tag="$tag$(git -C "$BUILD_CONTEXT" rev-parse --short HEAD 2>/dev/null | sed 's/^/-/')" || true
    IMAGE_URL="$host/${PROJECT_ID/://}/$AR_REPO/$SERVICE_NAME:$tag"

    log_step "Building $IMAGE_URL"
    # Cloud Run needs amd64, also when the build runs on an ARM Mac. Attestations
    # would add untagged manifests that confuse image cleanup.
    BUILDX_NO_DEFAULT_ATTESTATIONS=1 docker build --platform=linux/amd64 -t "$IMAGE_URL" \
        -f "${DOCKERFILE_PATH:-$BUILD_CONTEXT/Dockerfile}" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"} "$BUILD_CONTEXT" \
        || die "The image build failed. The Docker output above shows the reason."

    log_step "Pushing the image"
    if ! gcloud artifacts repositories describe "$AR_REPO" --location="$REGION" --project="$PROJECT_ID" >/dev/null 2>&1; then
        log_info "Creating Artifact Registry repository $AR_REPO"
        gcloud artifacts repositories create "$AR_REPO" --repository-format=docker \
            --location="$REGION" --project="$PROJECT_ID" --description="Cloud Run images"
    fi
    grep -qs "\"$host\"" "${DOCKER_CONFIG:-$HOME/.docker}/config.json" || gcloud auth configure-docker "$host" --quiet
    docker push "$IMAGE_URL" || die "The image push failed. Check access with: cloudrun doctor"
}

add_flag() { [[ -z "$2" ]] || DEPLOY_ARGS+=("--$1=$2"); }

deploy_service() {
    local env_list
    DEPLOY_ARGS=(run deploy "$SERVICE_NAME" "--project=$PROJECT_ID" "--region=$REGION")
    if [[ "$BUILD_MODE" == source ]]; then add_flag source "$SOURCE_PATH"; else add_flag image "$IMAGE_URL"; fi
    add_flag port "$PORT"
    add_flag memory "$MEMORY"
    add_flag cpu "$CPU"
    add_flag concurrency "$CONCURRENCY"
    add_flag min-instances "$MIN_INSTANCES"
    add_flag max-instances "$MAX_INSTANCES"
    add_flag timeout "$TIMEOUT"
    add_flag ingress "$INGRESS"
    add_flag execution-environment "$EXEC_ENV"
    add_flag service-account "$SERVICE_ACCOUNT"
    add_flag add-cloudsql-instances "$CLOUDSQL"
    add_flag vpc-connector "$VPC_CONNECTOR"
    add_flag vpc-egress "$VPC_EGRESS"
    add_flag tag "$REV_TAG"
    add_flag revision-suffix "$REV_SUFFIX"
    # "update" keeps variables, secrets and labels that were set elsewhere.
    add_flag update-labels "$LABELS"
    add_flag update-secrets "$SECRETS"
    if (( ${#ENV_VARS[@]} )); then
        env_list=$(join_list "${ENV_VARS[@]}")
        add_flag update-env-vars "$env_list"
    fi
    case $PUBLIC in
        true)  DEPLOY_ARGS+=(--allow-unauthenticated) ;;
        false) DEPLOY_ARGS+=(--no-allow-unauthenticated) ;;
    esac
    [[ "$NO_TRAFFIC" != true ]] || DEPLOY_ARGS+=(--no-traffic)
    [[ "$NON_INTERACTIVE" != true ]] || DEPLOY_ARGS+=(--quiet)
    DEPLOY_ARGS+=(${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"})

    log_step "Deploying $SERVICE_NAME"
    [[ "$DRY_RUN" == true ]] || log_info "$(format_cmd gcloud "${DEPLOY_ARGS[@]}")"
    if ! gcloud "${DEPLOY_ARGS[@]}"; then
        log_error "The deployment failed. If the container did not start, read its logs:"
        echo "  $TOOLKIT_DIR/cloudrun logs $SERVICE_NAME --region $REGION --severity ERROR" >&2
        echo "Run 'cloudrun deploy' again to continue with the same settings." >&2
        EXPLAINED=true
        exit 1
    fi
}

report_result() {
    local url latest serving traffic
    if [[ "$DRY_RUN" == true ]]; then
        log_info "Dry run finished. Nothing was built or deployed."
        return 0
    fi
    traffic=$(gcloud run services describe "$SERVICE_NAME" --project="$PROJECT_ID" --region="$REGION" \
        --flatten='status.traffic[]' --format='value[separator="|"](status.url,status.latestReadyRevisionName,status.traffic.revisionName,status.traffic.percent)') || true
    IFS='|' read -r url latest serving <<< "$traffic"
    serving=$(awk -F'|' '$4 > 0 { print $3 }' <<< "$traffic" | paste -sd, -)
    log_success "Deployed $SERVICE_NAME"
    printf '\n  %s\n\n' "${BOLD}${url:-}${NC}"

    if [[ "$NO_TRAFFIC" == true ]]; then
        log_info "The new revision gets no traffic yet. Send it all traffic with: cloudrun traffic $SERVICE_NAME --latest"
    elif [[ -n "$latest" && ",$serving," != *",$latest,"* ]]; then
        log_warning "Traffic is pinned to $serving, so users do not see this version."
        log_warning "Send traffic to it with: cloudrun traffic $SERVICE_NAME --latest"
    elif [[ -n "$url" ]]; then
        check_url "$url" || log_info "Read the logs with: cloudrun logs $SERVICE_NAME"
    fi
    log_info "Next: cloudrun logs $SERVICE_NAME | cloudrun status $SERVICE_NAME | cloudrun rollback $SERVICE_NAME"
}

main() {
    parse_args "$@"
    if [[ "$INIT_DOCKERFILE" == true ]]; then
        generate_dockerfile "${SOURCE_PATH:-${BUILD_CONTEXT:-.}}"
        exit 0
    fi
    print_banner "Deploy to Cloud Run"
    find_settings
    require_gcloud
    ask_settings
    [[ -z "$ENV_FILE" ]] || read_env_file "$ENV_FILE"
    review_settings
    prepare_build
    save_checkpoint
    [[ "$BUILD_MODE" != docker ]] || build_with_docker
    deploy_service
    report_result
    save_config
    rm -f "$CHECKPOINT_FILE"
}

main "$@"
