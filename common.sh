#!/bin/bash

################################################################################
# Common functions for the Cloud Run scripts. Source this file, do not run it.
# Works with bash 3.2+ (the macOS default).
################################################################################

# shellcheck disable=SC2034 # used by the cloudrun command
TOOLKIT_VERSION="2.0.1"
TOOLKIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Strict mode in an interactive shell would close the user's terminal on the
# first failing command, so only scripts get it.
if [[ $- != *i* ]]; then
    set -euo pipefail
    trap on_exit EXIT
    { exec 3<&0; } 2>/dev/null || true  # the script's own input, for prompts inside pipelines
fi

DRY_RUN=${DRY_RUN:-false}
NON_INTERACTIVE=${NON_INTERACTIVE:-false}
ASSUME_YES=${ASSUME_YES:-false}

# --- Output -------------------------------------------------------------------
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-}" != dumb ]]; then
    RED=$'\033[0;31m' GREEN=$'\033[0;32m' YELLOW=$'\033[1;33m' BLUE=$'\033[0;34m'
    MAGENTA=$'\033[0;35m' CYAN=$'\033[0;36m' BOLD=$'\033[1m' NC=$'\033[0m'
else
    RED='' GREEN='' YELLOW='' BLUE='' MAGENTA='' CYAN='' BOLD='' NC=''
fi

log_info()    { printf '%s\n' "${BLUE}[INFO]${NC} $*"; }
log_success() {
    # A dry run must not claim that something happened.
    if [[ "$DRY_RUN" == true ]]; then printf '%s\n' "${CYAN}[DRY-RUN]${NC} Would finish with: $*"
    else printf '%s\n' "${GREEN}[SUCCESS]${NC} $*"; fi
}
log_step()    { printf '\n%s\n' "${MAGENTA}[STEP]${NC} $*"; }
log_warning() { printf '%s\n' "${YELLOW}[WARNING]${NC} $*" >&2; }
log_error()   { printf '%s\n' "${RED}[ERROR]${NC} $*" >&2; }
die()         { log_error "$@"; EXPLAINED=true; exit 1; }

# Never stop silently: unexpected failures say how to get more detail.
on_exit() {
    local code=$?
    [[ $code -eq 0 || $code -eq 130 || "${EXPLAINED:-}" == true ]] \
        || log_error "Stopped (exit code $code). Add --debug to see every command."
}

print_banner() {
    printf '\n%s\n' "${BOLD}${CYAN}$1${NC}"
    [[ -z "${2:-}" ]] || printf '%s\n' "$2"
}

# --- External commands --------------------------------------------------------
# gcloud, docker and curl are wrapped below, and `command -v` also finds
# functions. Only `type -P` tells whether the real program is installed.
has_cmd() { type -P "$1" >/dev/null 2>&1; }

# Print a command so that it can be pasted, with env var values hidden.
format_cmd() {
    local arg out=""
    for arg in "$@"; do
        case $arg in
            --set-env-vars=*|--update-env-vars=*|--build-arg=*) arg="${arg%%=*}=(hidden)" ;;
            *[!A-Za-z0-9_./:=@,+%-]*|"") arg=$(printf '%q' "$arg") ;;
        esac
        out="$out $arg"
    done
    printf '%s\n' "${out# }"
}

run_external() {
    if [[ "$DRY_RUN" == true ]]; then
        printf '%s\n' "${CYAN}[DRY-RUN]${NC} $(format_cmd "$@")" >&2
        return 0
    fi
    # Call the program by its path. With `command NAME`, bash 3.2 ends the script
    # on failure even inside `if` and `||`.
    local program
    program=$(type -P "$1") || { log_error "$1 is not installed. Run: $TOOLKIT_DIR/cloudrun setup"; return 127; }
    shift
    "$program" "$@"
}
gcloud() { run_external gcloud "$@"; }
docker() { run_external docker "$@"; }
curl()   { run_external curl "$@"; }

# --- Prompts ------------------------------------------------------------------
# End of input switches to non-interactive mode instead of crashing or looping.
read_input() {
    local __in=""
    if ! IFS= read -r -p "$2" __in; then
        NON_INTERACTIVE=true
        echo
    fi
    printf -v "$1" '%s' "$__in"
}

# confirm "Question?" [y|n]: non-interactive runs take the default answer.
confirm() {
    local default=${2:-n} hint="[y/N]" choice=""
    [[ "$default" == y ]] && hint="[Y/n]"
    [[ "$NON_INTERACTIVE" == true ]] || read_input choice "$1 $hint: "
    [[ "${choice:-$default}" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# For actions that destroy something: only --yes or a typed "y" counts.
confirm_danger() { [[ "$ASSUME_YES" == true || "$DRY_RUN" == true ]] || confirm "$1" n; }

# ask VAR "Prompt" [default] [validator]
# Keeps VAR when a flag, the environment or a config file already set it.
# Without a default the value is required. An empty default makes it optional.
ask() {
    local __name=$1 __prompt=$2 __default=${3:-} __check=${4:-} __value="${!1:-}"
    if [[ -n "$__value" ]]; then
        [[ -z "$__check" ]] || "$__check" "$__value" || exit 1
        return 0
    fi
    while true; do
        __value=""
        [[ "$NON_INTERACTIVE" == true ]] || read_input __value "$__prompt${__default:+ [$__default]}: "
        __value=${__value:-$__default}
        if [[ -z "$__value" ]]; then
            [[ $# -lt 3 ]] || break
            [[ "$NON_INTERACTIVE" != true ]] || die "Missing value: $__prompt (set $__name or pass its flag)"
            log_error "A value is required"
        elif [[ -z "$__check" ]] || "$__check" "$__value"; then
            break
        elif [[ "$NON_INTERACTIVE" == true ]]; then
            exit 1
        fi
    done
    printf -v "$__name" '%s' "$__value"
}

# choose VAR "Title" option...: numbered menu, returns 1 at end of input.
choose() {
    local __name=$1 __option COLUMNS=1 PS3="Choose a number: "
    printf '\n%s\n' "${BOLD}$2${NC}"
    shift 2
    select __option in "$@"; do
        if [[ -n "$__option" ]]; then
            printf -v "$__name" '%s' "$__option"
            return 0
        fi
        log_error "Enter a number from 1 to $#"
    done
    return 1
}

# --- Validation ---------------------------------------------------------------
valid_service_name() {
    [[ "$1" =~ ^[a-z]([a-z0-9-]{0,47}[a-z0-9])?$ ]] && return 0
    log_error "Invalid service name '$1': use 1-49 lowercase letters, digits or dashes, start with a letter, do not end with a dash"
    return 1
}
valid_memory() {
    [[ "$1" =~ ^[1-9][0-9]*(Mi|Gi|M|G)$ ]] && return 0
    log_error "Invalid memory '$1': use a value such as 512Mi or 2Gi"
    return 1
}
valid_cpu() {
    [[ "$1" =~ ^([12468]|0?\.[0-9]+|[1-9][0-9]*m)$ ]] && return 0
    log_error "Invalid CPU '$1': use 1, 2, 4, 6, 8 or a fraction such as 0.5"
    return 1
}
in_range() { # label value min max
    [[ "$2" =~ ^[0-9]{1,9}$ ]] && (( 10#$2 >= $3 && 10#$2 <= $4 )) && return 0
    log_error "Invalid $1 '$2': use a whole number from $3 to $4"
    return 1
}
valid_port()        { in_range "port" "$1" 1 65535; }
valid_concurrency() { in_range "concurrency" "$1" 1 1000; }
valid_timeout()     { in_range "timeout" "$1" 1 3600; }
valid_instances()   { in_range "instance count" "$1" 0 10000; }
valid_env_var() {
    [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] && return 0
    log_error "Invalid variable '${1%%=*}': use KEY=VALUE"
    return 1
}

valid_secret() {
    [[ "$1" =~ ^(/[^=]+|[A-Za-z_][A-Za-z0-9_]*)=[^=]+:[^:=]+$ ]] && return 0
    log_error "Invalid secret '$1': use ENV_NAME=SECRET:VERSION or /path/file=SECRET:VERSION"
    return 1
}

memory_mib() {
    local n=${1%%[!0-9]*}
    [[ "$1" == *G* ]] && n=$((n * 1024))
    echo "$n"
}

# Reject combinations that Cloud Run refuses, before a slow build starts.
# Arguments may be empty: Cloud Run then keeps its own value.
valid_resources() { # memory cpu concurrency exec_env min max
    local mem="" cpu=$2 max_mem=0 min_mem=0
    [[ -z "$1" ]] || mem=$(memory_mib "$1")
    if [[ -n "$mem" && "$4" == gen2 && "$mem" -lt 512 ]]; then
        log_error "The gen2 environment needs at least 512Mi of memory (got $1)"; return 1
    fi
    if [[ "$cpu" == *.* || "$cpu" == *m ]] && [[ "${3:-1}" != 1 ]]; then
        log_error "Less than 1 CPU needs concurrency 1 (got $3)"; return 1
    fi
    case $cpu in
        1) max_mem=4096 ;;
        2) max_mem=8192 ;;
        4) max_mem=16384 min_mem=2048 ;;
        6) max_mem=24576 min_mem=4096 ;;
        8) max_mem=32768 min_mem=4096 ;;
    esac
    if [[ -n "$mem" && $max_mem -gt 0 ]] && (( mem > max_mem || mem < min_mem )); then
        log_error "$cpu CPU does not work with $1 of memory (allowed: ${min_mem}Mi to ${max_mem}Mi)"; return 1
    fi
    if [[ -n "$5" && -n "$6" ]] && (( 10#$5 > 10#$6 )); then
        log_error "Minimum instances ($5) is higher than maximum instances ($6)"; return 1
    fi
}

# Folder name as a valid service name, used as the suggested name.
default_service_name() {
    local name
    name=$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed -E 's/^[^a-z]+//; s/-+$//' | cut -c1-49)
    echo "${name:-my-service}"
}

# --- Google Cloud context -----------------------------------------------------
GCP_ACCOUNT=${GCP_ACCOUNT:-}

# Fill GCP_ACCOUNT, PROJECT_ID and REGION from the local gcloud config. This is one
# gcloud start instead of four, and it makes no API call, so dry runs use it too.
load_gcloud_context() {
    local account="" project="" region=""
    if has_cmd gcloud; then
        IFS='|' read -r account project region < <(command gcloud config list \
            --format='value[separator="|"](core.account,core.project,run.region)' 2>/dev/null) || true
    fi
    GCP_ACCOUNT=${GCP_ACCOUNT:-$account}
    PROJECT_ID=${PROJECT_ID:-$project}
    REGION=${REGION:-$region}
}

# Check tools and login, then settle PROJECT_ID and REGION.
require_gcloud() {
    load_gcloud_context
    if [[ "$DRY_RUN" == true ]]; then
        PROJECT_ID=${PROJECT_ID:-my-project}
    else
        has_cmd gcloud || die "The gcloud CLI is not installed. Run: $TOOLKIT_DIR/cloudrun setup"
        [[ -n "$GCP_ACCOUNT" ]] || die "You are not logged in to Google Cloud. Run: gcloud auth login"
    fi
    if [[ -z "$PROJECT_ID" && "$NON_INTERACTIVE" != true ]]; then
        log_info "Your projects:"
        gcloud projects list --format='table(projectId,name)' || true
    fi
    ask PROJECT_ID "Google Cloud project ID"
    ask REGION "Region (for example us-central1, europe-west1, asia-east1)" "us-central1"
}

# Print an Authorization header for `curl -H @-`. This keeps the token out of the
# process list and out of --debug output.
auth_header() (
    { set +x; } 2>/dev/null
    printf 'Authorization: Bearer %s\n' "$(gcloud auth "$1" 2>/dev/null)"
)

# Request a URL and report status and time. Private services get a second try
# with the user's identity token.
check_url() {
    local url=$1 result code
    local opts=(-s -o /dev/null -m 60 -w '%{http_code} %{time_total}')
    log_info "Testing $url"
    result=$(curl "${opts[@]}" "$url") || true
    if [[ "$result" == 40[13]* ]]; then
        log_info "The service is private. Trying again with your identity..."
        result=$(auth_header print-identity-token | curl "${opts[@]}" -H @- "$url") || true
    fi
    [[ "$DRY_RUN" != true ]] || return 0
    code=${result%% *}
    case $code in
        2*|3*) log_success "HTTP $code in ${result#* }s" ;;
        4*)    log_warning "HTTP $code in ${result#* }s: the service answers, but not with a page for this path and identity" ;;
        *)     log_error "HTTP ${code:-000}: the service did not answer correctly"; return 1 ;;
    esac
}

# parse_common_flag FLAG [VALUE]: sets SHIFT to the number of arguments used,
# returns 1 when the flag is not a common one.
# shellcheck disable=SC2034 # callers read SHIFT
parse_common_flag() {
    SHIFT=1
    case $1 in
        --project|--region) [[ -n "${2:-}" ]] || die "$1 needs a value"; SHIFT=2 ;;
    esac
    case $1 in
        --project)         PROJECT_ID=$2 ;;
        --region)          REGION=$2 ;;
        -y|--yes)          NON_INTERACTIVE=true ASSUME_YES=true ;;
        --non-interactive) NON_INTERACTIVE=true ;;
        --dry-run)         DRY_RUN=true ;;
        --debug)           set -x ;;
        *) return 1 ;;
    esac
    export DRY_RUN NON_INTERACTIVE ASSUME_YES
}

# Add KEY=VALUE lines from a .env file to the ENV_VARS array.
read_env_file() {
    local line key value
    [[ -f "$1" ]] || die "Env file not found: $1"
    while IFS= read -r line || [[ -n "$line" ]]; do
        line=${line%$'\r'}
        line=${line#"${line%%[![:space:]]*}"}
        line=${line#export }
        [[ -n "$line" && "$line" != \#* ]] || continue
        valid_env_var "$line" || die "Cannot read $1"
        key=${line%%=*} value=${line#*=}
        case $value in
            \"*\") value=${value#\"}; value=${value%\"} ;;
            \'*\') value=${value#\'}; value=${value%\'} ;;
        esac
        if [[ "$key" == PORT ]]; then
            log_warning "Skipped PORT from $1: Cloud Run sets it (use --port)"
            continue
        fi
        ENV_VARS+=("$key=$value")
    done < "$1"
}

# Join values for gcloud list flags. gcloud splits on commas unless another
# delimiter is declared as ^DELIM^, so pick one that no value contains.
join_list() {
    local delim item out=""
    for delim in ',' '@@' '##' '|~|' '<;>'; do
        [[ "$*" == *"$delim"* ]] || break
        delim=""
    done
    [[ -n "$delim" ]] || die "Cannot pass these values to gcloud. Use an env file instead."
    for item in "$@"; do out="$out$delim$item"; done
    out=${out#"$delim"}
    [[ "$delim" == , ]] || out="^$delim^$out"
    printf '%s' "$out"
}

# --- Files --------------------------------------------------------------------
# write_file PATH: write stdin to PATH. An existing file is never lost: it needs
# a confirmation and is kept as PATH.bak.
write_file() {
    local path=$1 content
    content=$(cat)
    if [[ "$DRY_RUN" == true ]]; then
        log_info "[DRY-RUN] Would write $path"
        return 0
    fi
    if [[ -e "$path" ]]; then
        if [[ "$content" == "$(cat "$path")" ]]; then
            log_info "Unchanged: $path"
            return 0
        fi
        # stdin held the content, so ask on the terminal.
        if [[ "$ASSUME_YES" != true ]] && ! confirm "$path already exists. Replace it (a backup is kept)?" n <&3; then
            log_warning "Kept your existing $path"
            return 0
        fi
        cp -p "$path" "$path.bak"
    fi
    mkdir -p "$(dirname "$path")"
    printf '%s\n' "$content" > "$path"
    log_success "Created: $path"
}

# render_template NAME KEY=VALUE...: replace each __KEY__ in templates/NAME.
render_template() {
    local content pair
    content=$(cat "$TOOLKIT_DIR/templates/$1")
    shift
    for pair in "$@"; do content=${content//"__${pair%%=*}__"/${pair#*=}}; done
    printf '%s\n' "$content"
}
