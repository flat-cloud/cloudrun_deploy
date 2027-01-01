#!/bin/bash

################################################################################
# Install the tools for Cloud Run, log in and enable the APIs.
# With --check it only reports what is missing and changes nothing.
################################################################################

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

REQUIRED_APIS=(run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com)

usage() {
    cat <<'HELP'
Usage: cloudrun setup [--docker]   Install tools, log in, choose a project, enable APIs
       cloudrun doctor             Only check, change nothing

  --docker     Also install Docker (needed only for 'cloudrun deploy --docker')

Options: --project ID, --region NAME, --yes, --dry-run, --debug
HELP
}

# --- Check --------------------------------------------------------------------

missing_apis() {
    local enabled api
    enabled=$(gcloud services list --enabled --project="$PROJECT_ID" --format='value(config.name)') || return 1
    for api in "${REQUIRED_APIS[@]}"; do
        grep -qx "$api" <<< "$enabled" || echo "$api"
    done
}

check_environment() {
    local ok=true apis
    log_step "Checking your setup"
    load_gcloud_context

    if has_cmd gcloud; then log_success "gcloud CLI"
    else log_error "gcloud CLI is missing. Fix: cloudrun setup"; ok=false; fi

    if [[ -n "$GCP_ACCOUNT" ]]; then log_success "Logged in as $GCP_ACCOUNT"
    else log_error "Not logged in. Fix: gcloud auth login"; ok=false; fi

    if [[ -n "$PROJECT_ID" ]]; then log_success "Project $PROJECT_ID"
    else log_error "No default project. Fix: gcloud config set project PROJECT_ID"; ok=false; fi

    if [[ -n "$REGION" ]]; then log_success "Region $REGION"
    else log_warning "No default region, us-central1 is used. Change: gcloud config set run/region REGION"; fi

    if [[ "$ok" == true && "$DRY_RUN" != true ]]; then
        # Without billing, enabling the APIs fails too, so this comes first.
        case $(gcloud billing projects describe "$PROJECT_ID" --format='value(billingEnabled)' --quiet 2>/dev/null || true) in
            (True)  log_success "Billing is on" ;;
            (False) log_error "Billing is off for $PROJECT_ID. Fix this first: https://console.cloud.google.com/billing/linkedaccount?project=$PROJECT_ID"; ok=false ;;
            (*)     log_warning "Cannot read the billing status of $PROJECT_ID. Cloud Run needs billing to be on." ;;
        esac
        if ! apis=$(missing_apis); then
            log_error "Cannot read the APIs of $PROJECT_ID. Check the project ID, your access and billing."; ok=false
        elif [[ -n "$apis" ]]; then
            log_error "APIs not enabled: $(paste -sd' ' - <<< "$apis"). Fix: cloudrun setup"; ok=false
        else
            log_success "Required APIs are enabled"
        fi
    fi

    if ! has_cmd docker; then log_info "Docker is not installed (only needed for --docker builds)"
    elif docker info >/dev/null 2>&1; then log_success "Docker is running"
    else log_warning "Docker is installed but not running, or you have no access (only needed for --docker builds)"; fi
    has_cmd jq || log_info "jq is not installed (only needed for 'cloudrun metrics')"

    [[ "$ok" == true ]]
}

# --- Install ------------------------------------------------------------------

detect_os() { # sets OS_FAMILY (apt, dnf, macos, other), DISTRO and CODENAME
    OS_FAMILY=other DISTRO="" CODENAME=""
    if [[ "$OSTYPE" == darwin* ]]; then OS_FAMILY=macos; return; fi
    [[ -r /etc/os-release ]] || return 0
    # Derived systems (Mint, Pop!_OS, Rocky) name their parent in ID_LIKE. The
    # subshell keeps os-release variables away from ours. Bash 3.2 needs the
    # opening parentheses in this case statement.
    IFS='|' read -r DISTRO CODENAME < <(
        # shellcheck disable=SC1091
        . /etc/os-release
        case " ${ID:-} ${ID_LIKE:-} " in
            (*" ubuntu "*) echo "ubuntu|${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}" ;;
            (*" debian "*) echo "debian|${DEBIAN_CODENAME:-${VERSION_CODENAME:-}}" ;;
            (*" rhel "*|*" centos "*) echo "centos|" ;;
            (*" fedora "*) echo "fedora|" ;;
            (*) echo "|" ;;
        esac
    )
    case $DISTRO in
        ubuntu|debian) OS_FAMILY=apt ;;
        centos|fedora) OS_FAMILY=dnf ;;
    esac
}

as_root() {
    if [[ "$DRY_RUN" == true ]]; then
        echo "[DRY-RUN] sudo $*" >&2
        case $1 in tee|gpg) cat >/dev/null ;; esac  # these read from a pipe
        return 0
    fi
    if [[ $EUID -eq 0 ]]; then "$@"; else sudo "$@"; fi
}

install_packages() {
    case $OS_FAMILY in
        apt) as_root apt-get update -q && as_root apt-get install -y -q "$@" ;;
        dnf) if has_cmd dnf; then as_root dnf install -y "$@"; else as_root yum install -y "$@"; fi ;;
        macos) has_cmd brew || die "Install Homebrew first (https://brew.sh), or install by hand: $*"; brew install "$@" ;;
        *) die "Install these with your package manager: $*" ;;
    esac
}

add_apt_key() { # url file
    as_root install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "$1" | as_root gpg --dearmor --yes -o "/etc/apt/keyrings/$2"
}

install_gcloud() {
    if has_cmd gcloud; then log_success "The gcloud CLI is already installed"; return 0; fi
    log_step "Installing the gcloud CLI"
    case $OS_FAMILY in
        apt)
            install_packages ca-certificates curl gnupg
            add_apt_key https://packages.cloud.google.com/apt/doc/apt-key.gpg cloud.google.gpg
            echo "deb [signed-by=/etc/apt/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
                | as_root tee /etc/apt/sources.list.d/google-cloud-sdk.list >/dev/null
            install_packages google-cloud-cli ;;
        dnf)
            as_root tee /etc/yum.repos.d/google-cloud-sdk.repo >/dev/null <<REPO
[google-cloud-cli]
name=Google Cloud CLI
baseurl=https://packages.cloud.google.com/yum/repos/cloud-sdk-el9-$(uname -m)
enabled=1
gpgcheck=1
repo_gpgcheck=0
gpgkey=https://packages.cloud.google.com/yum/doc/rpm-package-key.gpg
REPO
            install_packages google-cloud-cli ;;
        macos) install_packages --cask gcloud-cli ;;
        *)
            curl -fsSL https://sdk.cloud.google.com | bash -s -- --disable-prompts
            export PATH="$HOME/google-cloud-sdk/bin:$PATH"
            log_warning "Add this to your shell profile: export PATH=\"\$HOME/google-cloud-sdk/bin:\$PATH\"" ;;
    esac
    [[ "$DRY_RUN" == true ]] || has_cmd gcloud || die "gcloud is still missing. See https://cloud.google.com/sdk/docs/install"
}

install_docker() {
    local packages=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin)
    if has_cmd docker; then log_success "Docker is already installed"; return 0; fi
    log_step "Installing Docker"
    case $OS_FAMILY in
        apt)
            install_packages ca-certificates curl gnupg
            add_apt_key "https://download.docker.com/linux/$DISTRO/gpg" docker.gpg
            echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/$DISTRO $CODENAME stable" \
                | as_root tee /etc/apt/sources.list.d/docker.list >/dev/null
            install_packages "${packages[@]}" ;;
        dnf)
            curl -fsSL "https://download.docker.com/linux/$DISTRO/docker-ce.repo" | as_root tee /etc/yum.repos.d/docker-ce.repo >/dev/null
            install_packages "${packages[@]}"
            as_root systemctl enable --now docker ;;
        macos)
            install_packages --cask docker-desktop
            log_info "Start Docker Desktop once before you build."
            return 0 ;;
        *) die "Install Docker by hand: https://docs.docker.com/get-docker/" ;;
    esac
    as_root usermod -aG docker "$(id -un)"
    log_warning "Log out and in again before you use Docker without sudo."
}

configure_gcloud() {
    local apis
    log_step "Google Cloud account and project"
    load_gcloud_context
    if [[ -z "$GCP_ACCOUNT" ]]; then
        [[ "$NON_INTERACTIVE" != true || "$DRY_RUN" == true ]] || die "Not logged in. Run: gcloud auth login"
        gcloud auth login
    fi
    require_gcloud
    gcloud config set project "$PROJECT_ID"
    gcloud config set run/region "$REGION"

    apis=$(missing_apis) || die "Cannot read the APIs of $PROJECT_ID. Check the project ID and your access."
    if [[ -n "$apis" ]]; then
        log_step "Enabling APIs (this can take a minute)"
        # One call for all APIs is much faster than one call for each.
        # shellcheck disable=SC2086 # one argument per API
        gcloud services enable $apis --project="$PROJECT_ID"
    fi
    log_success "Required APIs are enabled"
}

main() {
    local check=false with_docker=false
    while (( $# )); do
        [[ "$1" != --*=* ]] || set -- "${1%%=*}" "${1#*=}" "${@:2}"
        if parse_common_flag "$@"; then shift "$SHIFT"; continue; fi
        case $1 in
            --check) check=true ;;
            --docker) with_docker=true ;;
            --help|-h) usage; exit 0 ;;
            *) die "Unknown option: $1 (see --help)" ;;
        esac
        shift
    done
    if [[ "$check" == true ]]; then
        check_environment && { log_success "Your setup is ready"; exit 0; }
        EXPLAINED=true
        exit 1
    fi

    print_banner "Cloud Run setup" "Installs missing tools, logs you in and enables the APIs"
    confirm "Continue?" y || exit 0
    detect_os
    install_gcloud
    if [[ "$with_docker" != true ]] && ! has_cmd docker \
        && confirm "Install Docker too? Cloud Build works without it" n; then with_docker=true; fi
    [[ "$with_docker" != true ]] || install_docker
    has_cmd jq || install_packages jq
    configure_gcloud
    log_success "Setup finished. Go to your app's folder and run: $TOOLKIT_DIR/cloudrun deploy"
}

main "$@"
