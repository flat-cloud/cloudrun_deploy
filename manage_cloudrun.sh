#!/bin/bash

################################################################################
# Manage Cloud Run services: as single commands or through a menu.
################################################################################

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
    cat <<'HELP'
Manage Cloud Run services.

Usage: cloudrun <command> [service] [options]

Commands ask for the service and for missing values when you leave them out.

  menu                                 Open the interactive menu
  list                                 List services in all regions
  status    [service]                  Show a service and its revisions
  url       [service]                  Print only the URL
  logs      [service] [--follow] [--since 1h] [--severity ERROR] [--limit 50]
  env       [service] [list | set KEY=VALUE... | unset KEY... | file .env] [--show-values]
  scale     [service] [--memory 1Gi] [--cpu 2] [--concurrency 80] [--min 0] [--max 10] [--timeout 300]
  image     [service] [url]            Switch to another image
  traffic   [service] [--latest | REVISION=PERCENT...]
  rollback  [service] [revision]       Default: the revision before the current one
  access    [service] [public | private | user:someone@example.com]
  test      [service] [path]           Request a path and show status and time
  metrics   [service]                  Requests, latency and instances in the last hour
  export    [service] [file]           Save the service definition as YAML
  domains   [list | create SERVICE DOMAIN | delete DOMAIN]
  cleanup   [service] [--keep 10]      Delete old container images
  delete    [service]                  Delete the service

Options: --project ID, --region NAME, --yes, --dry-run, --debug, --help
HELP
}

COMMANDS="list status url logs env scale image traffic rollback access test metrics export domains cleanup delete"
SERVICE_NAME=${SERVICE_NAME:-}

run_svc() {
    local verb=$1
    shift
    gcloud run services "$verb" "$@" --project="$PROJECT_ID" --region="$REGION"
}

# Set SERVICE_NAME from the argument, the earlier choice, or a list.
pick_service() {
    SERVICE_NAME=${1:-$SERVICE_NAME}
    if [[ -n "$SERVICE_NAME" ]]; then
        valid_service_name "$SERVICE_NAME" || exit 1
        return 0
    fi
    [[ "$NON_INTERACTIVE" != true ]] || die "Name the service (see --help)"
    choose_service || die "No service chosen"
}

choose_service() {
    local names name list=()
    names=$(run_svc list --format='value(metadata.name)') || return 1
    while IFS= read -r name; do [[ -z "$name" ]] || list+=("$name"); done <<< "$names"
    if (( ${#list[@]} == 0 )); then
        log_warning "No services in $REGION of project $PROJECT_ID. Use another region, or run: cloudrun deploy"
        return 1
    fi
    choose SERVICE_NAME "Which service?" "${list[@]}"
}

list_revisions() {
    gcloud run revisions list --service="$SERVICE_NAME" --project="$PROJECT_ID" --region="$REGION" \
        --sort-by='~metadata.creationTimestamp' "$@"
}

# Comma-separated names of the revisions that get traffic now.
serving_revisions() {
    run_svc describe "$SERVICE_NAME" --flatten='status.traffic[]' \
        --format='value[separator="|"](status.traffic.revisionName,status.traffic.percent)' \
        | awk -F'|' '$2 > 0 { print $1 }' | paste -sd, -
}

cmd_list() {
    gcloud run services list --project="$PROJECT_ID"
}

cmd_status() {
    pick_service "${1:-}"
    run_svc describe "$SERVICE_NAME"
    log_step "Latest revisions"
    list_revisions --limit=5
}

cmd_url() {
    pick_service "${1:-}"
    run_svc describe "$SERVICE_NAME" --format='value(status.url)'
}

cmd_logs() {
    local follow=false since="" severity="" limit=50 service="" choice args=()
    while (( $# )); do
        case $1 in
            --follow|-f) follow=true; shift; continue ;;
            --since|--severity|--limit) [[ -n "${2:-}" ]] || die "$1 needs a value" ;;
            -*) die "Unknown option: $1" ;;
            *) service=$1; shift; continue ;;
        esac
        case $1 in
            --since)    since=$2 ;;
            --severity) severity=$(tr '[:lower:]' '[:upper:]' <<< "$2") ;;
            --limit)    limit=$2 ;;
        esac
        shift 2
    done
    pick_service "$service"
    if [[ -n "${IN_MENU:-}" ]]; then
        choose choice "Which logs?" "Latest 50 lines" "Errors only" "Time range" "Follow live (Ctrl+C stops)" || return 0
        case $choice in
            Errors*) severity=ERROR ;;
            Time*)   ask since "How far back? (30m, 2h, 1d)" "1h" ;;
            Follow*) follow=true ;;
        esac
    fi
    [[ -z "$since" || "$since" =~ ^[0-9]+[smhdw]$ ]] || die "Invalid time '$since': use a value such as 30m, 2h or 1d"
    in_range "limit" "$limit" 1 10000 || exit 1
    [[ -z "$severity" || "$severity" =~ ^(DEBUG|INFO|NOTICE|WARNING|ERROR|CRITICAL|ALERT|EMERGENCY)$ ]] \
        || die "Invalid severity '$severity': use DEBUG, INFO, NOTICE, WARNING, ERROR or CRITICAL"
    [[ -z "$severity" ]] || args+=("--log-filter=severity>=$severity")
    args+=("--project=$PROJECT_ID" "--region=$REGION")
    if [[ "$follow" == true ]]; then
        gcloud beta run services logs tail "$SERVICE_NAME" "${args[@]}"
    else
        [[ -z "$since" ]] || args+=("--freshness=$since")
        gcloud run services logs read "$SERVICE_NAME" --limit="$limit" "${args[@]}"
    fi
}

cmd_env() {
    local action="" show=false words=() word joined input
    for word in "$@"; do
        if [[ "$word" == --show-values ]]; then show=true; else words+=("$word"); fi
    done
    set -- ${words[@]+"${words[@]}"}
    case ${1:-} in
        list|set|unset|file) ;;
        *) pick_service "${1:-}"; [[ $# -eq 0 ]] || shift ;;
    esac
    pick_service ""
    action=${1:-}
    [[ $# -eq 0 ]] || shift
    if [[ -z "$action" && -n "${IN_MENU:-}" ]]; then
        choose action "Environment variables" list set unset file || return 0
    fi
    ENV_VARS=()
    case ${action:-list} in
        list)
            word='table(spec.template.spec.containers.env.name:label=NAME,spec.template.spec.containers.env.valueFrom.secretKeyRef.name:label=SECRET'
            [[ "$show" != true ]] || word="$word,spec.template.spec.containers.env.value:label=VALUE"
            run_svc describe "$SERVICE_NAME" --flatten='spec.template.spec.containers[].env[]' --format="$word)"
            [[ "$show" == true ]] || log_info "Values are hidden. Show them with --show-values."
            return 0 ;;
        set)
            if (( $# == 0 )); then ask input "Variable KEY=VALUE"; set -- "$input"; fi
            for word in "$@"; do valid_env_var "$word" || exit 1; ENV_VARS+=("$word"); done ;;
        file)
            input=${1:-}
            ask input "Path to the .env file" .env
            read_env_file "$input" ;;
        unset)
            if (( $# == 0 )); then ask input "Variable names, comma-separated"; set -- "$input"; fi
            joined=$(IFS=,; echo "$*")
            run_svc update "$SERVICE_NAME" --remove-env-vars="$joined"
            log_success "Removed: $joined"
            return 0 ;;
        *) die "Unknown action '$action': use list, set, unset or file" ;;
    esac
    (( ${#ENV_VARS[@]} )) || die "No variables given"
    # "update" keeps every other variable. "set" would delete them.
    joined=$(join_list "${ENV_VARS[@]}")
    run_svc update "$SERVICE_NAME" --update-env-vars="$joined"
    log_success "Updated ${#ENV_VARS[@]} variable(s). Other variables did not change."
}

cmd_scale() {
    local service="" memory="" cpu="" concurrency="" min="" max="" timeout="" args=()
    while (( $# )); do
        case $1 in
            --memory|--cpu|--concurrency|--min|--max|--timeout)
                [[ -n "${2:-}" ]] || die "$1 needs a value"
                printf -v "${1#--}" '%s' "$2"
                shift 2 ;;
            -*) die "Unknown option: $1" ;;
            *) service=$1; shift ;;
        esac
    done
    pick_service "$service"
    if [[ -z "$memory$cpu$concurrency$min$max$timeout" ]]; then
        log_info "Press Enter to keep the current value."
        ask memory "Memory (for example 512Mi, 2Gi)" "" valid_memory
        ask cpu "CPU (1, 2, 4, 6, 8)" "" valid_cpu
        ask concurrency "Requests per instance at the same time" "" valid_concurrency
        ask min "Minimum instances" "" valid_instances
        ask max "Maximum instances" "" valid_instances
        ask timeout "Request timeout in seconds" "" valid_timeout
    fi
    [[ -z "$memory" ]]      || { valid_memory "$memory" || exit 1; args+=("--memory=$memory"); }
    [[ -z "$cpu" ]]         || { valid_cpu "$cpu" || exit 1; args+=("--cpu=$cpu"); }
    [[ -z "$concurrency" ]] || { valid_concurrency "$concurrency" || exit 1; args+=("--concurrency=$concurrency"); }
    [[ -z "$min" ]]         || { valid_instances "$min" || exit 1; args+=("--min-instances=$min"); }
    [[ -z "$max" ]]         || { valid_instances "$max" || exit 1; args+=("--max-instances=$max"); }
    [[ -z "$timeout" ]]     || { valid_timeout "$timeout" || exit 1; args+=("--timeout=$timeout"); }
    (( ${#args[@]} )) || { log_info "Nothing to change"; return 0; }
    valid_resources "$memory" "$cpu" "$concurrency" "" "$min" "$max" || exit 1
    run_svc update "$SERVICE_NAME" "${args[@]}"
    log_success "Updated $SERVICE_NAME"
}

cmd_image() {
    local image=${2:-}
    pick_service "${1:-}"
    ask image "New image URL"
    run_svc update "$SERVICE_NAME" --image="$image"
    log_success "$SERVICE_NAME now uses $image"
}

cmd_traffic() {
    local split
    pick_service "${1:-}"
    [[ $# -eq 0 ]] || shift
    if (( $# == 0 )); then
        list_revisions --limit=10
        ask split "Split (REVISION=PERCENT,REVISION=PERCENT or 'latest')"
        set -- "$split"
    fi
    if [[ "$1" == latest || "$1" == --latest ]]; then
        run_svc update-traffic "$SERVICE_NAME" --to-latest
        log_success "All traffic goes to the latest revision, also after the next deployment."
        return 0
    fi
    split=$(IFS=,; echo "$*")
    [[ "$split" =~ ^[a-z0-9-]+=[0-9]+(,[a-z0-9-]+=[0-9]+)*$ ]] || die "Invalid split '$split': use REVISION=PERCENT"
    run_svc update-traffic "$SERVICE_NAME" --to-revisions="$split"
    log_success "Traffic is now $split"
    log_warning "New deployments get no traffic until you run: cloudrun traffic $SERVICE_NAME --latest"
}

# The newest ready revision that is older than the ones serving now.
previous_revision() { # serving, "name|ready" lines on stdin, newest first
    local name ready seen=false
    while IFS='|' read -r name ready; do
        if [[ ",$1," == *",$name,"* ]]; then seen=true
        elif [[ "$seen" == true && "$ready" == True ]]; then echo "$name"; return 0
        fi
    done
}

cmd_rollback() {
    local target=${2:-} serving revisions
    pick_service "${1:-}"
    if [[ -z "$target" && "$DRY_RUN" != true ]]; then
        serving=$(serving_revisions)
        revisions=$(list_revisions --limit=50 --format='value[separator="|"](metadata.name,status.conditions[0].status)')
        target=$(previous_revision "$serving" <<< "$revisions")
        log_info "Serving now: ${serving:-nothing}"
        if [[ -z "$target" ]] || ! confirm "Roll back to $target?" y; then
            [[ "$NON_INTERACTIVE" != true ]] || die "No earlier ready revision to roll back to"
            list_revisions --limit=10
            target=""
            ask target "Revision to roll back to"
        fi
    fi
    target=${target:-PREVIOUS_REVISION}  # only a dry run gets here without one
    run_svc update-traffic "$SERVICE_NAME" --to-revisions="$target=100"
    log_success "All traffic goes to $target"
    log_warning "New deployments get no traffic until you run: cloudrun traffic $SERVICE_NAME --latest"
}

cmd_access() {
    local who=${2:-} members member
    pick_service "${1:-}"
    if [[ -z "$who" ]]; then
        [[ "$NON_INTERACTIVE" != true ]] || die "Say who gets access: public, private or a member such as user:someone@example.com"
        choose who "Who can call $SERVICE_NAME?" public private "one more person or service account" || return 0
        [[ "$who" == public || "$who" == private ]] || { who=""; ask who "Member (user:someone@example.com)"; }
    fi
    case $who in
        public) who=allUsers ;;
        private)
            members=$(run_svc get-iam-policy "$SERVICE_NAME" --flatten='bindings[].members[]' \
                --format='value[separator=" "](bindings.role,bindings.members)')
            for member in allUsers allAuthenticatedUsers; do
                if grep -qx "roles/run.invoker $member" <<< "$members"; then
                    run_svc remove-iam-policy-binding "$SERVICE_NAME" --member="$member" --role=roles/run.invoker >/dev/null
                fi
            done
            log_success "$SERVICE_NAME needs a login. The change can take a minute to apply."
            return 0 ;;
        *:*) ;;
        *) die "Invalid member '$who': use public, private, or a form such as user:someone@example.com" ;;
    esac
    run_svc add-iam-policy-binding "$SERVICE_NAME" --member="$who" --role=roles/run.invoker >/dev/null
    log_success "$who can call $SERVICE_NAME"
}

cmd_test() {
    local url path=${2:-/}
    pick_service "${1:-}"
    url=$(run_svc describe "$SERVICE_NAME" --format='value(status.url)')
    check_url "${url:-https://$SERVICE_NAME.example}/${path#/}"
}

# Read one metric for the last hour from the Monitoring API. gcloud has no
# command for this.
read_metric() { # metric aligner reducer group_by jq_row
    auth_header print-access-token | curl -fsS -m 30 -G -H @- \
        "https://monitoring.googleapis.com/v3/projects/$PROJECT_ID/timeSeries" \
        --data-urlencode "filter=metric.type=\"run.googleapis.com/$1\" AND resource.labels.service_name=\"$SERVICE_NAME\" AND resource.labels.location=\"$REGION\"" \
        --data-urlencode "interval.startTime=$(jq -nr 'now - 3600 | floor | todate')" \
        --data-urlencode "interval.endTime=$(jq -nr 'now | floor | todate')" \
        --data-urlencode "aggregation.alignmentPeriod=3600s" \
        --data-urlencode "aggregation.perSeriesAligner=$2" \
        --data-urlencode "aggregation.crossSeriesReducer=$3" \
        --data-urlencode "aggregation.groupByFields=$4" \
        | { [[ "$DRY_RUN" == true ]] || jq -r "if (.timeSeries // []) == [] then \"  no data\" else .timeSeries[] | (.points[0].value | .doubleValue // (.int64Value | tonumber)) as \$v | $5 end"; }
}

cmd_metrics() {
    pick_service "${1:-}"
    if has_cmd jq || [[ "$DRY_RUN" == true ]]; then
        log_step "$SERVICE_NAME, last hour"
        echo "Requests by status:"
        read_metric request_count ALIGN_DELTA REDUCE_SUM metric.labels.response_code_class \
            '"  \(.metric.labels.response_code_class): \($v)"' || log_warning "Could not read this metric"
        echo "Latency, 95th percentile:"
        read_metric request_latencies ALIGN_DELTA REDUCE_PERCENTILE_95 resource.labels.service_name \
            '"  \($v | round) ms"' || log_warning "Could not read this metric"
        echo "Instances, highest count:"
        read_metric container/instance_count ALIGN_MAX REDUCE_SUM metric.labels.state \
            '"  \(.metric.labels.state): \($v)"' || log_warning "Could not read this metric"
    else
        log_warning "Install jq to see numbers here"
    fi
    log_info "Charts: https://console.cloud.google.com/run/detail/$REGION/$SERVICE_NAME/metrics?project=$PROJECT_ID"
}

cmd_export() {
    local file=${2:-} yaml
    pick_service "${1:-}"
    file=${file:-${SERVICE_NAME}_config.yaml}
    yaml=$(run_svc describe "$SERVICE_NAME" --format=export)
    write_file "$file" <<< "$yaml"
    log_info "Restore it with: gcloud run services replace $file --region=$REGION"
    log_warning "The file contains environment variable values. Do not commit secrets."
}

cmd_domains() {
    local action=${1:-} domain=""
    [[ -n "$action" || -z "${IN_MENU:-}" ]] || choose action "Domains" list create delete || return 0
    case ${action:-list} in
        list)
            gcloud beta run domain-mappings list --project="$PROJECT_ID" --region="$REGION" ;;
        create)
            domain=${3:-}
            pick_service "${2:-}"
            ask domain "Domain (app.example.com)"
            gcloud beta run domain-mappings create --service="$SERVICE_NAME" --domain="$domain" --project="$PROJECT_ID" --region="$REGION"
            log_success "Mapped $domain. Add the DNS records above at your domain provider." ;;
        delete)
            domain=${2:-}
            ask domain "Domain to remove"
            confirm_danger "Remove the mapping for $domain?" || { log_info "Nothing was removed"; return 0; }
            gcloud beta run domain-mappings delete --domain="$domain" --project="$PROJECT_ID" --region="$REGION" --quiet
            log_success "Removed the mapping for $domain" ;;
        *) die "Unknown action '$action': use list, create or delete" ;;
    esac
}

# Digests to delete: all but the newest KEEP, and never one that serves traffic.
old_digests() { # keep in_use, digests on stdin, newest first
    local digest n=0
    while IFS= read -r digest; do
        n=$((n + 1))
        if [[ -n "$digest" ]] && (( n > $1 )) && ! grep -qF "$digest" <<< "$2"; then echo "$digest"; fi
    done
}

cmd_cleanup() {
    local service="" keep=10 image serving in_use digests old digest failed=0
    while (( $# )); do
        case $1 in
            --keep) in_range "--keep" "${2:-}" 1 10000 || exit 1; keep=$2; shift 2 ;;
            -*) die "Unknown option: $1" ;;
            *) service=$1; shift ;;
        esac
    done
    pick_service "$service"
    image=$(run_svc describe "$SERVICE_NAME" --format='value(spec.template.spec.containers[0].image)')
    [[ "$DRY_RUN" != true ]] || { log_info "[DRY-RUN] Would list images and delete all but the newest $keep"; return 0; }
    image=${image%@*}
    [[ "${image##*/}" != *:* ]] || image=${image%:*}
    [[ "$image" == *-docker.pkg.dev/* ]] || die "Cleanup works with Artifact Registry only. This service uses: $image"

    serving=$(serving_revisions)
    in_use=$(list_revisions --format='value[separator="|"](metadata.name,status.imageDigest)' \
        | while IFS='|' read -r name digest; do [[ ",$serving," != *",$name,"* ]] || echo "$digest"; done)
    [[ "$in_use" == *sha256:* ]] || die "Cannot tell which image serves traffic, so nothing was deleted"
    digests=$(gcloud artifacts docker images list "$image" --sort-by='~updateTime' --format='value(version)')
    old=$(old_digests "$keep" "$in_use" <<< "$digests")
    if [[ -z "$old" ]]; then log_success "Nothing to clean up"; return 0; fi

    log_warning "These images of $image will be deleted. You cannot redeploy them afterwards:"
    sed 's/^/  /' <<< "$old"
    confirm_danger "Delete $(grep -c . <<< "$old") image(s)?" || { log_info "Nothing was deleted"; return 0; }
    while IFS= read -r digest; do
        gcloud artifacts docker images delete "$image@$digest" --delete-tags --quiet < /dev/null || failed=$((failed + 1))
    done <<< "$old"
    (( failed == 0 )) || die "$failed image(s) could not be deleted"
    log_success "Cleanup finished"
}

cmd_delete() {
    pick_service "${1:-}"
    confirm_danger "Delete $SERVICE_NAME in $REGION ($PROJECT_ID)? This cannot be undone." \
        || { log_info "Nothing was deleted (use --yes in scripts)"; return 0; }
    run_svc delete "$SERVICE_NAME" --quiet
    log_success "Deleted $SERVICE_NAME"
}

# Run one action. A failure returns to the menu instead of ending the session.
run_from_menu() {
    local code
    trap : INT  # Ctrl+C stops the action, not the menu
    set +e
    ( set -e; "$@" )
    code=$?
    set -e
    trap - INT
    (( code == 0 || code == 130 )) || log_warning "That did not work. You are back in the menu."
}

menu() {
    local choice command
    IN_MENU=true
    print_banner "Cloud Run services"
    run_from_menu cmd_list
    while true; do
        choose choice "${SERVICE_NAME:-No service chosen} | $REGION | $PROJECT_ID" \
            "Choose a service" "List services" "Status" "Logs" "Environment variables" "Scale and resources" \
            "Change image" "Traffic split" "Roll back" "Access" "Test" "Metrics" "Export configuration" "Domains" \
            "Clean up images" "Delete service" "Change project or region" "Exit" || return 0
        case $choice in
            "Choose a service") SERVICE_NAME=""; command="" ;;
            "List services") command="list" ;;
            "Status") command="status" ;;
            "Logs") command="logs" ;;
            "Environment variables") command="env" ;;
            "Scale and resources") command="scale" ;;
            "Change image") command="image" ;;
            "Traffic split") command="traffic" ;;
            "Roll back") command="rollback" ;;
            "Access") command="access" ;;
            "Test") command="test" ;;
            "Metrics") command="metrics" ;;
            "Export configuration") command="export" ;;
            "Domains") command="domains" ;;
            "Clean up images") command="cleanup" ;;
            "Delete service") command="delete" ;;
            "Change project or region")
                choice=$PROJECT_ID; PROJECT_ID=""; ask PROJECT_ID "Project ID" "$choice"
                choice=$REGION; REGION=""; ask REGION "Region" "$choice"
                SERVICE_NAME=""
                continue ;;
            Exit) return 0 ;;
        esac
        case $command in
            list|domains) ;;
            *)  # Choose here, not in the subshell, so that the menu remembers it.
                [[ -n "$SERVICE_NAME" ]] || choose_service || continue ;;
        esac
        [[ -z "$command" ]] || run_from_menu "cmd_$command"
        [[ "$command" != delete ]] || SERVICE_NAME=""
    done
}

main() {
    local args=()
    while (( $# )); do
        [[ "$1" != --*=* ]] || set -- "${1%%=*}" "${1#*=}" "${@:2}"
        if parse_common_flag "$@"; then shift "$SHIFT"; continue; fi
        case $1 in --help|-h) usage; exit 0 ;; esac
        args+=("$1")
        shift
    done
    set -- ${args[@]+"${args[@]}"}
    if [[ -n "${1:-}" && "$1" != menu && " $COMMANDS " != *" $1 "* ]]; then
        die "Unknown command '$1' (see --help)"
    fi
    require_gcloud
    case ${1:-menu} in
        menu) menu ;;
        *) local command=$1; shift; "cmd_$command" "$@" ;;
    esac
}

main "$@"
