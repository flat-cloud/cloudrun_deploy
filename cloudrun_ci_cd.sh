#!/bin/bash

################################################################################
# Create CI/CD pipelines for Cloud Run: GitHub Actions or Cloud Build.
################################################################################

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

usage() {
    cat <<'HELP'
Create a CI/CD pipeline. Run this in the root folder of your repository.

Usage: cloudrun ci [github | cloudbuild | cloudbuild-tests | makefile | extras | permissions] [options]

  github            GitHub Actions workflow, with login that needs no key file
  cloudbuild        cloudbuild.yaml: build, push, deploy
  cloudbuild-tests  The same, with Node.js tests first and a request at the end
  makefile          Makefile with cloudrun-* targets
  extras            .gcloudignore and .env.example
  permissions       Let Cloud Build deploy to Cloud Run

Options:
  --service NAME, --repo NAME (Artifact Registry), --branch NAME, --github OWNER/REPO
  --files-only      Only write files, change nothing in Google Cloud or GitHub
  --project ID, --region NAME, --yes, --dry-run, --debug

Files that you already have are replaced only after you agree, with a .bak copy.
HELP
}

SERVICE_NAME=${SERVICE_NAME:-} AR_REPO=${AR_REPO:-} BRANCH="" GITHUB_REPO="" FILES_ONLY=false
POOL=github

ask_service() {
    ask SERVICE_NAME "Service name" "$(default_service_name)" valid_service_name
    ask AR_REPO "Artifact Registry repository" "cloud-run-apps"
}

ask_branch() {
    ask BRANCH "Branch that deploys" "$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's!^origin/!!' | grep . || echo main)"
}

ensure_image_repo() {
    gcloud artifacts repositories describe "$AR_REPO" --location="$REGION" --project="$PROJECT_ID" >/dev/null 2>&1 \
        || gcloud artifacts repositories create "$AR_REPO" --repository-format=docker \
            --location="$REGION" --project="$PROJECT_ID" --description="Cloud Run images"
}

enable_apis() {
    log_step "Enabling APIs"
    gcloud services enable run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com \
        iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com --project="$PROJECT_ID"
}

# Give a deployer what it needs and no more. It may act only as the service
# account that runs the service, not as every account in the project.
grant_deploy_roles() { # member
    local role
    for role in roles/run.developer roles/artifactregistry.writer roles/logging.logWriter; do
        gcloud projects add-iam-policy-binding "$PROJECT_ID" --member="$1" --role="$role" --condition=None --quiet >/dev/null
    done
    gcloud iam service-accounts add-iam-policy-binding "$PROJECT_NUMBER-compute@developer.gserviceaccount.com" \
        --member="$1" --role=roles/iam.serviceAccountUser --project="$PROJECT_ID" --quiet >/dev/null
    log_success "Deploy roles granted to $1"
    log_info "If your service runs as its own service account, grant roles/iam.serviceAccountUser on that account too."
}

load_project_number() {
    PROJECT_NUMBER=$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')
    PROJECT_NUMBER=${PROJECT_NUMBER:-123456789}  # empty only in a dry run
}

setup_cloudbuild_permissions() {
    local account
    log_step "Permissions for Cloud Build"
    load_project_number
    # New projects build as the Compute Engine account, older ones as the Cloud Build account.
    account=$(gcloud builds get-default-service-account --project="$PROJECT_ID" --format='value(serviceAccountEmail)')
    account=${account##*/}
    grant_deploy_roles "serviceAccount:${account:-$PROJECT_NUMBER-compute@developer.gserviceaccount.com}"
}

create_cloudbuild() { # basic|tested
    ask_service
    log_step "Cloud Build pipeline"
    render_template "cloudbuild.$1.yaml" "SERVICE=$SERVICE_NAME" "REGION=$REGION" "REPO=$AR_REPO" | write_file cloudbuild.yaml
    create_extras
    [[ "$FILES_ONLY" != true ]] || return 0
    confirm "Enable the APIs and give Cloud Build permission to deploy?" y || return 0
    enable_apis
    ensure_image_repo
    setup_cloudbuild_permissions
    log_success "Run the pipeline with: gcloud builds submit --config=cloudbuild.yaml --project=$PROJECT_ID"
    if confirm "Also run it on every push to GitHub?" n; then create_trigger; fi
}

create_trigger() {
    ask_branch
    ask GITHUB_REPO "GitHub repository (owner/name)" "$(detect_github_repo)" valid_github_repo
    [[ -n "$GITHUB_REPO" ]] || die "Name the repository with --github owner/name"
    log_info "Connect the repository first: https://console.cloud.google.com/cloud-build/triggers/connect?project=$PROJECT_ID"
    confirm "Is the repository connected?" y || return 0
    gcloud builds triggers create github --name="$SERVICE_NAME-deploy" \
        --repo-owner="${GITHUB_REPO%/*}" --repo-name="${GITHUB_REPO#*/}" --branch-pattern="^$BRANCH\$" \
        --build-config=cloudbuild.yaml --project="$PROJECT_ID"
    log_success "Pushes to $BRANCH now deploy $SERVICE_NAME"
}

valid_github_repo() {
    [[ "$1" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] && return 0
    log_error "Invalid repository '$1': use owner/name"
    return 1
}

detect_github_repo() {
    git remote get-url origin 2>/dev/null | sed -nE 's!^(https://([^@/]*@)?github\.com/|git@github\.com:)([^/]+/[^/]+)$!\3!p' | sed 's/\.git$//'
}

create_github_workflow() {
    ask_service
    ask_branch
    log_step "GitHub Actions workflow"
    render_template github-deploy.yml "SERVICE=$SERVICE_NAME" "REGION=$REGION" "REPO=$AR_REPO" "BRANCH=$BRANCH" \
        | write_file .github/workflows/deploy-to-cloudrun.yml
    [[ -f Dockerfile ]] || log_warning "The workflow needs a Dockerfile. Create one with: cloudrun dockerfile"
    [[ "$FILES_ONLY" != true ]] || return 0
    if confirm "Set up the login between GitHub and project $PROJECT_ID now?" y; then
        setup_github_login
    else
        log_info "Do it later with: cloudrun ci github"
    fi
}

# Workload Identity Federation: GitHub proves which repository runs, and only
# that repository may act as the deployer account. No key file exists.
setup_github_login() {
    local deployer="github-deployer@$PROJECT_ID.iam.gserviceaccount.com" provider
    ask GITHUB_REPO "GitHub repository (owner/name)" "$(detect_github_repo)" valid_github_repo
    [[ -n "$GITHUB_REPO" ]] || die "Name the repository with --github owner/name"
    enable_apis
    ensure_image_repo
    load_project_number

    log_step "Login for $GITHUB_REPO"
    gcloud iam service-accounts describe "$deployer" --project="$PROJECT_ID" >/dev/null 2>&1 \
        || gcloud iam service-accounts create github-deployer --display-name="GitHub Actions deployer" --project="$PROJECT_ID"
    grant_deploy_roles "serviceAccount:$deployer"
    gcloud iam workload-identity-pools describe "$POOL" --location=global --project="$PROJECT_ID" >/dev/null 2>&1 \
        || gcloud iam workload-identity-pools create "$POOL" --location=global --display-name="GitHub Actions" --project="$PROJECT_ID"
    # Without the owner condition, any repository on GitHub could get a token.
    gcloud iam workload-identity-pools providers describe "$(provider_id)" --workload-identity-pool="$POOL" \
        --location=global --project="$PROJECT_ID" >/dev/null 2>&1 \
        || gcloud iam workload-identity-pools providers create-oidc "$(provider_id)" --workload-identity-pool="$POOL" \
            --location=global --project="$PROJECT_ID" \
            --issuer-uri=https://token.actions.githubusercontent.com \
            --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository" \
            --attribute-condition="assertion.repository_owner == '${GITHUB_REPO%/*}'"
    gcloud iam service-accounts add-iam-policy-binding "$deployer" --project="$PROJECT_ID" \
        --role=roles/iam.workloadIdentityUser --quiet \
        --member="principalSet://iam.googleapis.com/projects/$PROJECT_NUMBER/locations/global/workloadIdentityPools/$POOL/attribute.repository/$GITHUB_REPO" >/dev/null

    provider="projects/$PROJECT_NUMBER/locations/global/workloadIdentityPools/$POOL/providers/$(provider_id)"
    if has_cmd gh && [[ "$DRY_RUN" != true ]] && confirm "Save the three settings as secrets in $GITHUB_REPO with the gh CLI?" y; then
        gh secret set GCP_PROJECT_ID --repo "$GITHUB_REPO" --body "$PROJECT_ID"
        gh secret set WIF_PROVIDER --repo "$GITHUB_REPO" --body "$provider"
        gh secret set WIF_SERVICE_ACCOUNT --repo "$GITHUB_REPO" --body "$deployer"
        log_success "Commit the workflow and push to $BRANCH to deploy"
    else
        printf '\n%s\n' "Add these secrets at https://github.com/$GITHUB_REPO/settings/secrets/actions"
        printf '  %-20s %s\n' GCP_PROJECT_ID "$PROJECT_ID" WIF_PROVIDER "$provider" WIF_SERVICE_ACCOUNT "$deployer"
    fi
}

# Provider IDs allow 4-32 lowercase letters, digits and dashes.
provider_id() { echo "gh-$(tr '[:upper:]' '[:lower:]' <<< "${GITHUB_REPO%/*}")" | cut -c1-32; }

create_extras() {
    render_template gcloudignore | write_file .gcloudignore
    render_template env.example | write_file .env.example
}

create_makefile() {
    local path="$TOOLKIT_DIR/cloudrun"
    ask_service
    [[ "$path" != "$PWD"/* ]] || path="./${path#"$PWD"/}"
    render_template Makefile "SERVICE=$SERVICE_NAME" "REGION=$REGION" "CLOUDRUN=$path" | write_file Makefile
}

run_choice() {
    case $1 in
        github) create_github_workflow ;;
        cloudbuild) create_cloudbuild basic ;;
        cloudbuild-tests) create_cloudbuild tested ;;
        makefile) create_makefile ;;
        extras) create_extras ;;
        permissions) setup_cloudbuild_permissions ;;
        *) die "Unknown pipeline '$1' (see --help)" ;;
    esac
}

main() {
    local pipeline="" choice
    while (( $# )); do
        [[ "$1" != --*=* ]] || set -- "${1%%=*}" "${1#*=}" "${@:2}"
        if parse_common_flag "$@"; then shift "$SHIFT"; continue; fi
        case $1 in
            --help|-h) usage; exit 0 ;;
            --files-only) FILES_ONLY=true; shift; continue ;;
            --service|--repo|--branch|--github) [[ -n "${2:-}" ]] || die "$1 needs a value" ;;
            -*) die "Unknown option: $1 (see --help)" ;;
            *) pipeline=$1; shift; continue ;;
        esac
        case $1 in
            --service) SERVICE_NAME=$2 ;;
            --repo) AR_REPO=$2 ;;
            --branch) BRANCH=$2 ;;
            --github) GITHUB_REPO=$2 ;;
        esac
        shift 2
    done
    [[ -n "$pipeline" || "$NON_INTERACTIVE" != true ]] || die "Name a pipeline (see --help)"
    require_gcloud
    if [[ -n "$pipeline" ]]; then run_choice "$pipeline"; return; fi

    print_banner "Cloud Run CI/CD" "Files are written to $(pwd)"
    while choose choice "What do you want to create?" \
        "github            GitHub Actions workflow (recommended)" \
        "cloudbuild        Cloud Build pipeline" \
        "cloudbuild-tests  Cloud Build pipeline with tests (Node.js)" \
        "makefile          Makefile with cloudrun-* targets" \
        "extras            .gcloudignore and .env.example" \
        "permissions       Let Cloud Build deploy to Cloud Run" \
        "Exit"
    do
        [[ "$choice" != Exit ]] || break
        run_choice "${choice%% *}"
    done
}

main "$@"
