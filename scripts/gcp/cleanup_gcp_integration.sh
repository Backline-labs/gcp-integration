#!/usr/bin/env bash
set -euo pipefail

# Backline AI GCP Integration - Cleanup Script
# Removes what install_gcp_integration.sh created in a project.

readonly POOL_ID="backline"
readonly CLOUD_ROLE_ID="backlineCloudReader"

CONNECTION="registry"
PROJECT_ID=""
DRY_RUN=false

usage() {
    cat <<USAGE
Usage: $(basename "$0") --project <project-id> [--connection registry|cloud] [--dry-run]

Removes one Backline AI connection's access from a project: its grants, its service account and
its trust rule. The workload identity pool is deleted with the last trust rule in it.

--connection is registry (default) or cloud, as given to the install script.

A deleted pool, trust rule or custom role keeps its name reserved for weeks; running the install
script again within that time restores it.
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
        --connection) CONNECTION=${2:-}; shift 2 ;;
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
case $CONNECTION in
    registry) SERVICE_ACCOUNT_NAME="backline-reader"; PROVIDER_ID="backline-aws"; ROLES=(roles/artifactregistry.reader) ;;
    cloud) SERVICE_ACCOUNT_NAME="backline-cloud-reader"; PROVIDER_ID="backline-cloud-aws"
        ROLES=(roles/browser roles/run.viewer roles/cloudsql.viewer roles/cloudkms.viewer roles/storage.bucketViewer
            roles/iam.roleViewer roles/container.clusterViewer "projects/${PROJECT_ID}/roles/${CLOUD_ROLE_ID}") ;;
    *) log_error "--connection must be registry or cloud"; exit 1 ;;
esac
if ! command -v gcloud &>/dev/null; then
    log_error "gcloud CLI not found. Install it, or run this script in Google Cloud Shell."
    exit 1
fi

SERVICE_ACCOUNT_EMAIL="${SERVICE_ACCOUNT_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

if gcloud iam service-accounts describe "$SERVICE_ACCOUNT_EMAIL" --project "$PROJECT_ID" &>/dev/null; then
    for role in "${ROLES[@]}"; do
        if gcloud projects get-iam-policy "$PROJECT_ID" --flatten="bindings[].members" \
            --filter="bindings.role=${role} AND bindings.members:serviceAccount:${SERVICE_ACCOUNT_EMAIL}" \
            --format="value(bindings.role)" | grep -q .; then
            run "remove $role from $SERVICE_ACCOUNT_EMAIL" \
                gcloud projects remove-iam-policy-binding "$PROJECT_ID" \
                --member "serviceAccount:${SERVICE_ACCOUNT_EMAIL}" \
                --role "$role" --condition=None
        fi
    done
    run "delete service account $SERVICE_ACCOUNT_EMAIL" \
        gcloud iam service-accounts delete "$SERVICE_ACCOUNT_EMAIL" --project "$PROJECT_ID" --quiet
else
    log_info "Service account not found, skipping"
fi

if [[ "$CONNECTION" == cloud ]] && role_deleted=$(gcloud iam roles describe "$CLOUD_ROLE_ID" --project "$PROJECT_ID" \
    --format="value(deleted)" 2>/dev/null) && [[ "$role_deleted" != True ]]; then
    run "delete custom role $CLOUD_ROLE_ID" \
        gcloud iam roles delete "$CLOUD_ROLE_ID" --project "$PROJECT_ID" --quiet
fi

pool_args=(--project "$PROJECT_ID" --location global)
if gcloud iam workload-identity-pools providers describe "$PROVIDER_ID" "${pool_args[@]}" \
    --workload-identity-pool "$POOL_ID" --format="value(state)" 2>/dev/null | grep -q ACTIVE; then
    run "delete trust rule '$PROVIDER_ID'" \
        gcloud iam workload-identity-pools providers delete "$PROVIDER_ID" "${pool_args[@]}" \
        --workload-identity-pool "$POOL_ID" --quiet
else
    log_info "Trust rule not found, skipping"
fi

if [[ "$DRY_RUN" != true ]] && gcloud iam workload-identity-pools describe "$POOL_ID" "${pool_args[@]}" \
    --format="value(state)" 2>/dev/null | grep -q ACTIVE && \
    ! gcloud iam workload-identity-pools providers list "${pool_args[@]}" --workload-identity-pool "$POOL_ID" \
    --filter="state=ACTIVE" --format="value(name)" 2>/dev/null | grep -q .; then
    run "delete workload identity pool '$POOL_ID'" \
        gcloud iam workload-identity-pools delete "$POOL_ID" "${pool_args[@]}" --quiet
fi

log_success "Backline AI ${CONNECTION} access removed from project $PROJECT_ID"
