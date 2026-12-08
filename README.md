# GCP Integration for Backline AI

Scripts for integrating Backline AI with Google Cloud.

## GCP Artifact Registry and GCP Package Registry (keyless)

Grant Backline AI read-only access to the container images and private packages in a project's Artifact Registry, without creating a service account key. One run serves both Backline connections.

**Prerequisites:** the `gcloud` CLI, logged in (`gcloud auth login`), or Google Cloud Shell; **Owner**, or Project IAM Admin with IAM Workload Identity Pool Admin and Service Account Admin, on the project. If the IAM, IAM Credentials, or Security Token Service API is not yet enabled in the project, the script enables it, which also needs Service Usage Admin and an account that has accepted the Google Cloud terms of service.

```bash
cd scripts/gcp

# Grant access. Choose your own external ID; Backline must present it to sign in.
./install_gcp_integration.sh --project <project-id> --external-id <id-you-choose>

# Remove access
./cleanup_gcp_integration.sh --project <project-id>
```

The install script creates:

- a service account, `backline-reader`, with **Artifact Registry Reader** on the project;
- a workload identity pool and an AWS provider that accept Backline's AWS role only when it presents your external ID;
- a binding that lets only that one identity act as the service account.

It prints three values: the workload identity provider, the service account email, and your external ID. Enter them in Backline under **Integrations > GCP Artifact Registry** for container images, and the same three under **Integrations > GCP Package Registry** for private packages (npm, PyPI, Go). Leave Service Account JSON empty in both.

Packages or images in another project: grant `backline-reader` the **Artifact Registry Reader** role on that project too.

Both scripts accept `--dry-run`, and the install script is safe to run again.
