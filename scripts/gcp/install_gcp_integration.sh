#!/usr/bin/env bash
set -euo pipefail

# Backline AI GCP Integration - Install Script
# Creates a read-only service account and a keyless trust (Workload Identity Federation) that lets
# Backline act as it. No service account key is created.

readonly DEFAULT_BACKLINE_ROLE_ARN="arn:aws:iam::198331734661:role/BacklineGoogleSignIn"
readonly SERVICE_ACCOUNT_NAME="backline-reader"
readonly POOL_ID="backline"
readonly PROVIDER_ID="backline-aws"
readonly REQUIRED_APIS=(iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com)

PROJECT_ID=""
EXTERNAL_ID=""
BACKLINE_ROLE_ARN="$DEFAULT_BACKLINE_ROLE_ARN"
DRY_RUN=false

usage() {
    cat <<USAGE
Usage: $(basename "$0") --project <project-id> --external-id <id> [OPTIONS]

Grants Backline AI read-only access to the container images and private packages in a project's
Artifact Registry, without a service account key.

Required:
    --project <project-id>    Project that hosts your container images
    --external-id <id>        An ID you choose (2-64 letters, digits, or + = , . @ - _).
                              Backline must present it to sign in; enter the same ID in Backline.

Options:
    --role-arn <arn>          Backline AWS role to trust (default: Backline production)
    --dry-run                 Show what would be done without making changes
    -h, --help                Show this help message

Example:
    $(basename "$0") --project my-project --external-id my-company-prod

When it finishes, the script prints the values to paste into Backline.
USAGE
    exit 0
}

log_info() { echo "[INFO] $*"; }
log_error() { echo "[ERROR] $*" >&2; }
log_success() { echo "[OK] $*"; }
log_dry() { echo "[DRY-RUN] $*"; }

# run <description> <command...>: runs the command, or only describes it on --dry-run.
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

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --project) PROJECT_ID=${2:-}; shift 2 ;;
            --external-id) EXTERNAL_ID=${2:-}; shift 2 ;;
            --role-arn) BACKLINE_ROLE_ARN=${2:-}; shift 2 ;;
            --dry-run) DRY_RUN=true; shift ;;
            -h|--help) usage ;;
            *) log_error "Unknown option: $1"; exit 1 ;;
        esac
    done

    if [[ -z "$PROJECT_ID" || -z "$EXTERNAL_ID" ]]; then
        log_error "--project and --external-id are required. See --help."
        exit 1
    fi
    if [[ ! "$EXTERNAL_ID" =~ ^[A-Za-z0-9_+=,.@-]{2,64}$ ]]; then
        log_error "--external-id must be 2-64 letters, digits, or + = , . @ - _"
        exit 1
    fi
    if [[ ! "$BACKLINE_ROLE_ARN" =~ ^arn:aws:iam::([0-9]{12}):role/([A-Za-z0-9_+=,.@-]+)$ ]]; then
        log_error "--role-arn must look like arn:aws:iam::<account>:role/<name>"
        exit 1
    fi
    AWS_ACCOUNT_ID=${BASH_REMATCH[1]}
    # The identity Google sees when Backline takes its role with your ID as the session name.
    BACKLINE_IDENTITY="arn:aws:sts::${AWS_ACCOUNT_ID}:assumed-role/${BASH_REMATCH[2]}/${EXTERNAL_ID}"
}

validate_gcloud_login() {
    if ! command -v gcloud &>/dev/null; then
        log_error "gcloud CLI not found. Install it, or run this script in Google Cloud Shell."
        exit 1
    fi
    if ! gcloud auth list --filter=status:ACTIVE --format="value(account)" 2>/dev/null | grep -q .; then
        log_error "Not logged in to Google Cloud. Run 'gcloud auth login' first."
        exit 1
    fi
    if ! PROJECT_NUMBER=$(gcloud projects describe "$PROJECT_ID" --format="value(projectNumber)" 2>/dev/null); then
        log_error "Project '$PROJECT_ID' not found, or you cannot read it."
        exit 1
    fi
    log_info "Google Cloud login validated (project: $PROJECT_ID, number: $PROJECT_NUMBER)"
}

enable_apis() {
    # Enabling asks more of the caller than the rest of the script (the Service Usage Admin role,
    # accepted Google Cloud terms), so APIs that are already on are left alone.
    local enabled missing=()
    enabled=$(gcloud services list --enabled --project "$PROJECT_ID" --format="value(config.name)" 2>/dev/null || true)
    for api in "${REQUIRED_APIS[@]}"; do
        grep -qx "$api" <<<"$enabled" || missing+=("$api")
    done
    if [[ ${#missing[@]} -eq 0 ]]; then
        log_info "Sign-in APIs already enabled"
        return 0
    fi
    run "enable the sign-in APIs (${missing[*]})" \
        gcloud services enable "${missing[@]}" --project "$PROJECT_ID"
}

create_service_account() {
    SERVICE_ACCOUNT_EMAIL="${SERVICE_ACCOUNT_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
    if gcloud iam service-accounts describe "$SERVICE_ACCOUNT_EMAIL" --project "$PROJECT_ID" &>/dev/null; then
        log_info "Service account already exists"
    else
        run "create service account $SERVICE_ACCOUNT_EMAIL" \
            gcloud iam service-accounts create "$SERVICE_ACCOUNT_NAME" --project "$PROJECT_ID" \
            --display-name "Backline AI (read-only)"
    fi
}

grant_registry_reader() {
    run "grant Artifact Registry Reader on project $PROJECT_ID" \
        gcloud projects add-iam-policy-binding "$PROJECT_ID" \
        --member "serviceAccount:${SERVICE_ACCOUNT_EMAIL}" \
        --role "roles/artifactregistry.reader" --condition=None
}

create_trust() {
    local condition="assertion.arn == '${BACKLINE_IDENTITY}'"
    local pool_args=(--project "$PROJECT_ID" --location global)
    local provider_args=("${pool_args[@]}" --workload-identity-pool "$POOL_ID")

    if gcloud iam workload-identity-pools describe "$POOL_ID" "${pool_args[@]}" &>/dev/null; then
        log_info "Workload identity pool already exists"
    else
        run "create workload identity pool '$POOL_ID'" \
            gcloud iam workload-identity-pools create "$POOL_ID" "${pool_args[@]}" \
            --display-name "Backline AI"
    fi

    # The provider accepts Backline's AWS role only when its session carries your ID.
    if gcloud iam workload-identity-pools providers describe "$PROVIDER_ID" "${provider_args[@]}" &>/dev/null; then
        run "update the trust rule to this role and ID" \
            gcloud iam workload-identity-pools providers update-aws "$PROVIDER_ID" "${provider_args[@]}" \
            --account-id "$AWS_ACCOUNT_ID" \
            --attribute-mapping "google.subject=assertion.arn" \
            --attribute-condition "$condition"
    else
        run "create the trust rule for this role and ID" \
            gcloud iam workload-identity-pools providers create-aws "$PROVIDER_ID" "${provider_args[@]}" \
            --account-id "$AWS_ACCOUNT_ID" \
            --attribute-mapping "google.subject=assertion.arn" \
            --attribute-condition "$condition"
    fi

    # Only that one identity may act as the service account, not everything in the pool.
    run "allow only Backline's identity to act as the service account" \
        gcloud iam service-accounts add-iam-policy-binding "$SERVICE_ACCOUNT_EMAIL" --project "$PROJECT_ID" \
        --role "roles/iam.workloadIdentityUser" \
        --member "principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${POOL_ID}/subject/${BACKLINE_IDENTITY}"
}

print_values() {
    cat <<VALUES

Enter these in Backline, under Integrations > GCP Artifact Registry for container images
and under Integrations > GCP Package Registry for private packages (the same values in both):

    Workload Identity Provider:  projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${POOL_ID}/providers/${PROVIDER_ID}
    Service Account Email:       ${SERVICE_ACCOUNT_EMAIL}
    External ID:                 ${EXTERNAL_ID}

Leave Service Account JSON empty. Google takes about a minute to apply a new trust: if Backline
reports a permission error right after this script, wait a minute and save again.
VALUES
}

main() {
    parse_args "$@"
    validate_gcloud_login
    enable_apis
    create_service_account
    grant_registry_reader
    create_trust
    print_values
}

main "$@"
