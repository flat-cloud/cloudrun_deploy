#!/bin/bash

################################################################################
# GCP Cloud Run - Helper Functions and Utilities
# This script provides common helper functions and utilities
################################################################################

# Source the common script
# shellcheck disable=SC2155 # empty results are handled by gcloud itself
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

################################################################################
# HELPER FUNCTIONS
################################################################################

# Use the argument, then the environment, then the local gcloud config.
default_region()  { echo "${1:-${REGION:-$(command gcloud config get-value run/region 2>/dev/null)}}"; }
default_project() { echo "${1:-${PROJECT_ID:-$(command gcloud config get-value project 2>/dev/null)}}"; }

# Get service URL
get_service_url() {
    local service_name=$1
    local region=$(default_region "${2:-}")
    local project=$(default_project "${3:-}")
    
    gcloud run services describe "$service_name" \
        --region="$region" \
        --project="$project" \
        --format='value(status.url)' 2>/dev/null
}

# Check if service exists
service_exists() {
    local service_name=$1
    local region=$(default_region "${2:-}")
    local project=$(default_project "${3:-}")
    
    gcloud run services describe "$service_name" \
        --region="$region" \
        --project="$project" &>/dev/null
}

# Get service status
get_service_status() {
    local service_name=$1
    local region=$(default_region "${2:-}")
    local project=$(default_project "${3:-}")
    
    gcloud run services describe "$service_name" \
        --region="$region" \
        --project="$project" \
        --format='value(status.conditions[0].status)' 2>/dev/null
}

# Wait for service to be ready
wait_for_service() {
    local service_name=$1
    local timeout=${2:-300}
    local region=$(default_region "${3:-}")
    local project=$(default_project "${4:-}")
    
    log_info "Waiting for service to be ready..."
    
    local elapsed=0
    while [ $elapsed -lt $timeout ]; do
        local status=$(get_service_status "$service_name" "$region" "$project")
        
        if [ "$status" = "True" ]; then
            log_success "Service is ready!"
            return 0
        fi
        
        sleep 5
        elapsed=$((elapsed + 5))
        echo -n "."
    done
    
    echo ""
    log_error "Timeout waiting for service"
    return 1
}

# Test service endpoint
test_endpoint() {
    local url=$1
    local expected_status=${2:-200}
    
    log_info "Testing endpoint: $url"
    
    local status_code=$(curl -s -o /dev/null -w "%{http_code}" "$url")
    
    if [ "$status_code" = "$expected_status" ]; then
        log_success "Test passed! Status: $status_code"
        return 0
    else
        log_error "Test failed! Expected: $expected_status, Got: $status_code"
        return 1
    fi
}

# Get latest revision
get_latest_revision() {
    local service_name=$1
    local region=$(default_region "${2:-}")
    local project=$(default_project "${3:-}")
    
    gcloud run revisions list \
        --service="$service_name" \
        --region="$region" \
        --project="$project" \
        --format='value(metadata.name)' \
        --limit=1 \
        --sort-by='~metadata.creationTimestamp' 2>/dev/null
}

# Get service image
get_service_image() {
    local service_name=$1
    local region=$(default_region "${2:-}")
    local project=$(default_project "${3:-}")
    
    gcloud run services describe "$service_name" \
        --region="$region" \
        --project="$project" \
        --format='value(spec.template.spec.containers[0].image)' 2>/dev/null
}

# Stream logs
stream_logs() {
    local service_name=$1
    local region=$(default_region "${2:-}")
    local project=$(default_project "${3:-}")
    
    gcloud beta run services logs tail "$service_name" \
        --region="$region" \
        --project="$project"
}

# Get service metrics
get_service_metrics() {
    "$TOOLKIT_DIR/manage_cloudrun.sh" metrics "$1" --project "$(default_project "${2:-}")" --region "$(default_region "${3:-}")"
}

# Create secret in Secret Manager
create_secret() {
    local secret_name=$1
    local project=$(default_project "${3:-}")

    secret_input "${2:-}" | gcloud secrets create "$secret_name" \
        --data-file=- \
        --project="$project"
}

# Print the value, or read it from stdin or a hidden prompt. A value in the
# arguments stays in the shell history, so prefer one of the other two.
secret_input() {
    local value=$1
    if [[ -n "$value" && "$value" != - ]]; then
        printf '%s' "$value"
    elif [[ -t 0 ]]; then
        IFS= read -r -s -p "Secret value (hidden): " value
        echo >&2
        printf '%s' "$value"
    else
        cat
    fi
}

# Update secret version
update_secret() {
    local secret_name=$1
    local project=$(default_project "${3:-}")

    secret_input "${2:-}" | gcloud secrets versions add "$secret_name" \
        --data-file=- \
        --project="$project"
}

# Grant secret access to service
grant_secret_access() {
    local secret_name=$1
    local service_name=$2
    local project=$(default_project "${3:-}")
    local project_number=$(gcloud projects describe "$project" --format="value(projectNumber)")
    
    local compute_sa="${project_number}-compute@developer.gserviceaccount.com"
    
    gcloud secrets add-iam-policy-binding "$secret_name" \
        --member="serviceAccount:$compute_sa" \
        --role="roles/secretmanager.secretAccessor" \
        --project="$project"
}

# Create Cloud SQL connection
create_cloudsql_connection() {
    local instance_name=$1
    local region=$(default_region "${4:-}")
    local project=$(default_project "${5:-}")
    
    local connection_name="${project}:${region}:${instance_name}"
    echo "$connection_name"
}

# Generate service account for Cloud Run
create_service_account() {
    local sa_name=$1
    local display_name=$2
    local project=$(default_project "${3:-}")
    
    gcloud iam service-accounts create "$sa_name" \
        --display-name="$display_name" \
        --project="$project"
    
    echo "${sa_name}@${project}.iam.gserviceaccount.com"
}

# Grant role to service account
grant_role_to_sa() {
    local sa_email=$1
    local role=$2
    local project=$(default_project "${3:-}")
    
    gcloud projects add-iam-policy-binding "$project" \
        --member="serviceAccount:$sa_email" \
        --role="$role"
}

# Enable service with custom service account
deploy_with_custom_sa() {
    local service_name=$1
    local sa_email=$2
    local image=$3
    local region=$(default_region "${4:-}")
    local project=$(default_project "${5:-}")
    
    gcloud run deploy "$service_name" \
        --image="$image" \
        --service-account="$sa_email" \
        --region="$region" \
        --project="$project" \
        --platform=managed
}

# Calculate estimated cost
estimate_cost() {
    # Approximate us-central1 prices, without the free tier. Check
    # https://cloud.google.com/run/pricing before you rely on them.
    awk -v requests="$1" -v ms="$2" -v mb="$3" -v cpu="$4" 'BEGIN {
        seconds = requests * ms / 1000
        r = requests * 0.0000004
        c = seconds * cpu * 0.000024
        m = seconds * mb / 1024 * 0.0000025
        printf "Estimated monthly cost: $%.2f\n  Requests: $%.2f\n  CPU: $%.2f\n  Memory: $%.2f\n", r + c + m, r, c, m
    }'
}

# Validate Cloud Run service name
validate_service_name() {
    valid_service_name "$1"
}

# Generate random service name
generate_service_name() {
    local prefix=${1:-service}
    local random_suffix=$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')
    echo "${prefix}-${random_suffix}"
}

# Backup service configuration
backup_service_config() {
    local service_name=$1
    local backup_dir=${2:-./.cloudrun_backups}
    local region=$(default_region "${3:-}")
    local project=$(default_project "${4:-}")
    
    mkdir -p "$backup_dir"
    local timestamp=$(date +%Y%m%d_%H%M%S)
    local backup_file="${backup_dir}/${service_name}_${timestamp}.yaml"
    
    # Only the "export" format can be restored with "services replace".
    local yaml
    yaml=$(gcloud run services describe "$service_name" \
        --region="$region" \
        --project="$project" \
        --format=export) || return 1
    (umask 077; printf '%s\n' "$yaml" > "$backup_file")
    
    log_success "Configuration backed up to: $backup_file"
}

# Restore service from backup
restore_service_config() {
    local backup_file=$1
    local region=$(default_region "${2:-}")
    local project=$(default_project "${3:-}")
    
    if [ ! -f "$backup_file" ]; then
        log_error "Backup file not found: $backup_file"
        return 1
    fi
    
    gcloud run services replace "$backup_file" \
        --region="$region" \
        --project="$project"
}

# Compare two revisions
compare_revisions() {
    local service_name=$1
    local revision1=$2
    local revision2=$3
    local region=$(default_region "${4:-}")
    local project=$(default_project "${5:-}")
    
    log_info "Comparing revisions..."
    echo ""
    
    echo "Revision 1: $revision1"
    gcloud run revisions describe "$revision1" \
        --region="$region" \
        --project="$project" \
        --format=json | jq '.spec.containers[0]'
    
    echo ""
    echo "Revision 2: $revision2"
    gcloud run revisions describe "$revision2" \
        --region="$region" \
        --project="$project" \
        --format=json | jq '.spec.containers[0]'
}

# Get service quota
get_quotas() {
    local project=$(default_project "${1:-}")
    
    log_info "Cloud Run quotas for project: $project"
    echo ""
    
    gcloud run services list \
        --project="$project" \
        --format='table(metadata.name, status.url, status.traffic[0].percent)' 2>/dev/null || true
}

# Clean up old revisions
cleanup_old_revisions() {
    local service_name=$1
    local keep_count=${2:-5}
    local region=$(default_region "${3:-}")
    local project=$(default_project "${4:-}")
    
    log_info "Cleaning up old revisions (keeping latest $keep_count)..."
    
    local revisions=$(gcloud run revisions list \
        --service="$service_name" \
        --region="$region" \
        --project="$project" \
        --format='value(metadata.name)' \
        --sort-by='~metadata.creationTimestamp')
    
    # A revision that gets traffic or has a tag cannot be deleted.
    local in_use
    in_use=$(gcloud run services describe "$service_name" --region="$region" --project="$project" \
        --flatten='status.traffic[]' --format='value(status.traffic.revisionName)') || return 1

    local count=0
    while IFS= read -r revision; do
        count=$((count + 1))
        if [[ -n "$revision" && $count -gt $keep_count ]] && ! grep -qx "$revision" <<< "$in_use"; then
            log_info "Deleting revision: $revision"
            gcloud run revisions delete "$revision" \
                --region="$region" \
                --project="$project" \
                --quiet < /dev/null
        fi
    done <<< "$revisions"
    
    log_success "Cleanup complete"
}

# Generate load test
generate_load_test() {
    local service_url=$1
    local requests=${2:-100}
    local concurrency=${3:-10}
    
    log_info "Running load test..."
    log_info "URL: $service_url"
    log_info "Requests: $requests"
    log_info "Concurrency: $concurrency"
    echo ""
    
    if has_cmd ab; then
        ab -n "$requests" -c "$concurrency" "$service_url"
    elif has_cmd hey; then
        hey -n "$requests" -c "$concurrency" "$service_url"
    else
        log_warning "No load testing tool found (ab or hey)"
        log_info "Install ApacheBench: sudo apt-get install apache2-utils"
        log_info "Or install hey: go install github.com/rakyll/hey@latest"
    fi
}

################################################################################
# UTILITY COMMANDS
################################################################################

# Show usage
show_usage() {
    cat << EOF
GCP Cloud Run Helper Functions

Usage: cloudrun helper <function_name> [arguments]
   or: source ${BASH_SOURCE[0]}, then call the functions in your own script

Available Functions:

Service Management:
  get_service_url <service> [region] [project]
  service_exists <service> [region] [project]
  get_service_status <service> [region] [project]
  wait_for_service <service> [timeout] [region] [project]
  get_latest_revision <service> [region] [project]
  get_service_image <service> [region] [project]

Monitoring:
  stream_logs <service> [region] [project]
  get_service_metrics <service> [project] [region]
  test_endpoint <url> [expected_status]

Secrets:
  create_secret <name> [value|-] [project]   (asks for the value, or reads stdin)
  update_secret <name> [value|-] [project]
  grant_secret_access <secret> <service> [project]

Service Accounts:
  create_service_account <name> <display_name> [project]
  grant_role_to_sa <sa_email> <role> [project]
  deploy_with_custom_sa <service> <sa_email> <image> [region] [project]

Utilities:
  validate_service_name <name>
  generate_service_name [prefix]
  backup_service_config <service> [backup_dir] [region] [project]
  restore_service_config <backup_file> [region] [project]
  compare_revisions <service> <rev1> <rev2> [region] [project]
  cleanup_old_revisions <service> [keep_count] [region] [project]
  estimate_cost <requests/month> <avg_duration_ms> <memory_mb> <cpu>
  generate_load_test <url> [requests] [concurrency]

Examples:
  get_service_url my-service
  test_endpoint https://my-service-xxx.run.app
  backup_service_config my-service
  cleanup_old_revisions my-service 3

EOF
}

# Run directly: call the named function, or show the usage.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    if [[ $# -eq 0 || "$1" == -h || "$1" == --help ]]; then
        show_usage
    else
        grep -qE "^  $1( |\$)" <<< "$(show_usage)" || die "Unknown function '$1'. Run without arguments for the list."
        "$@"
    fi
fi
