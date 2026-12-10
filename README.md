# GCP Integration for Backline AI

Scripts for integrating Backline AI with Google Cloud. `--connection registry` (the default) serves the two registry connections; `--connection cloud` serves GCP Cloud.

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

## GCP Cloud (keyless)

Grant Backline AI read-only access to how a project is configured, without creating a service account key. One connection covers one project; run the script once per project you connect.

**Prerequisites:** as above, plus Role Administrator on the project (included in Owner) to create the custom role.

```bash
cd scripts/gcp

./install_gcp_integration.sh --connection cloud --project <project-id> --external-id <id-you-choose>

./cleanup_gcp_integration.sh --connection cloud --project <project-id>
```

The install script creates, separate from the registry connection's:

- a service account, `backline-cloud-reader`, with Google's read-only roles Browser, Cloud Run Viewer, Cloud SQL Viewer, Cloud KMS Viewer, Storage Bucket Viewer, Role Viewer and Kubernetes Engine Cluster Viewer on the project, and a custom role, `backlineCloudReader`, of read permissions none of those cover (GKE workloads, networks, load balancers, firewalls, Cloud Armor, Identity-Aware Proxy settings, VMs and disks, Cloud Functions, log sinks, access policies);
- a trust rule, `backline-cloud-aws`, in the same workload identity pool, that accepts Backline's AWS role only when it presents your external ID;
- a binding that lets only that one identity act as the service account.

**What Backline can read.** Configuration, including the environment variables of running workloads (GKE, Cloud Run) and VM metadata (startup scripts, SSH public keys), which can carry secrets. Never bucket contents, log entries, database rows, Secret Manager values, or Kubernetes Secrets and ConfigMaps, and it cannot decrypt with your keys or change anything.

It prints four values: the project ID, the workload identity provider, the service account email and your external ID. Enter them in Backline under **Integrations > GCP Cloud**.
