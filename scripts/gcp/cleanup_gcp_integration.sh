#!/usr/bin/env bash
set -euo pipefail

# Backline AI GCP Integration - Cleanup Script
# Removes what install_gcp_integration.sh created in a project.

readonly SERVICE_ACCOUNT_NAME="backline-reader"
readonly POOL_ID="backline"

PROJECT_ID=""
DRY_RUN=false

usage() {
    cat <<USAGE
Usage: $(basename "$0") --project <project-id> [--dry-run]

Removes Backline AI's access from a project: the Artifact Registry Reader grant, the service
account, and the workload identity pool with its trust rule.

A deleted pool keeps its name reserved for 30 days; running the install script again within that
time restores it.
USAGE
    exit 0
}

log_info() { echo "[INFO] $*"; }
log_error() { echo "[ERROR] $*" >&2; }
log_success() { echo "[OK] $*"; }
log_dry() { echo "[DRY-RUN] $*"; }

run() {
    local description=$1
    shift
    if [[ "$DRY_RUN" == true ]]; then
        log_dry "Would $description"
        return 0
    fi
    if "$@" >/dev/null; then
        log_success "$description"
    else
        log_error "Failed to $description"
        exit 1
    fi
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --project) PROJECT_ID=${2:-}; shift 2 ;;
        --dry-run) DRY_RUN=true; shift ;;
        -h|--help) usage ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

if [[ -z "$PROJECT_ID" ]]; then
    log_error "--project is required. See --help."
    exit 1
fi
if ! command -v gcloud &>/dev/null; then
    log_error "gcloud CLI not found. Install it, or run this script in Google Cloud Shell."
    exit 1
fi

SERVICE_ACCOUNT_EMAIL="${SERVICE_ACCOUNT_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

if gcloud iam service-accounts describe "$SERVICE_ACCOUNT_EMAIL" --project "$PROJECT_ID" &>/dev/null; then
    if gcloud projects get-iam-policy "$PROJECT_ID" --flatten="bindings[].members" \
        --filter="bindings.role:roles/artifactregistry.reader AND bindings.members:serviceAccount:${SERVICE_ACCOUNT_EMAIL}" \
        --format="value(bindings.role)" | grep -q .; then
        run "remove Artifact Registry Reader from $SERVICE_ACCOUNT_EMAIL" \
            gcloud projects remove-iam-policy-binding "$PROJECT_ID" \
            --member "serviceAccount:${SERVICE_ACCOUNT_EMAIL}" \
            --role "roles/artifactregistry.reader" --condition=None
    fi
    run "delete service account $SERVICE_ACCOUNT_EMAIL" \
        gcloud iam service-accounts delete "$SERVICE_ACCOUNT_EMAIL" --project "$PROJECT_ID" --quiet
else
    log_info "Service account not found, skipping"
fi

if gcloud iam workload-identity-pools describe "$POOL_ID" --project "$PROJECT_ID" --location global \
    --format="value(state)" 2>/dev/null | grep -q ACTIVE; then
    run "delete workload identity pool '$POOL_ID' and its trust rule" \
        gcloud iam workload-identity-pools delete "$POOL_ID" --project "$PROJECT_ID" --location global --quiet
else
    log_info "Workload identity pool not found, skipping"
fi

log_success "Backline AI access removed from project $PROJECT_ID"
