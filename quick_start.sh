#!/bin/bash

################################################################################
# Guided first run: check the setup, fix it if needed, then deploy.
################################################################################

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

while (( $# )); do
    [[ "$1" != --*=* ]] || set -- "${1%%=*}" "${1#*=}" "${@:2}"
    parse_common_flag "$@" || die "Unknown option: $1"
    shift "$SHIFT"
done
export PROJECT_ID=${PROJECT_ID:-} REGION=${REGION:-}

print_banner "Cloud Run quick start" "Check your setup, then deploy the app in $(pwd)"

if ! "$TOOLKIT_DIR/setup_gcp_environment.sh" --check; then
    if ! confirm "Fix this now with the setup script?" y; then
        log_info "Run it later with: $TOOLKIT_DIR/cloudrun setup"
        exit 0
    fi
    "$TOOLKIT_DIR/setup_gcp_environment.sh"
fi

if confirm "Deploy the app in this folder now?" y; then
    "$TOOLKIT_DIR/deploy_to_cloudrun.sh"
fi

cat <<NEXT

What you can do next:
  cloudrun menu        Logs, scaling, traffic, rollback and more
  cloudrun ci          Deploy automatically on every push
  cloudrun help        All commands

Run it as $TOOLKIT_DIR/cloudrun, or link it into your PATH:
  ln -s "$TOOLKIT_DIR/cloudrun" ~/.local/bin/cloudrun
NEXT
