locals {
  pipeline = yamldecode(file("${path.module}/../collect/config/pipeline.yaml"))
  tables   = { for t in yamldecode(file("${path.module}/../collect/config/tables.yaml")).tables : t.table_id => t }
  prefix   = local.pipeline.prefix
  datasets = local.pipeline.datasets

  services = [
    "artifactregistry.googleapis.com",
    "bigquery.googleapis.com",
    "cloudbuild.googleapis.com",
    "cloudfunctions.googleapis.com",
    "composer.googleapis.com",
    "iam.googleapis.com",
    "run.googleapis.com",
    "secretmanager.googleapis.com",
    "storage.googleapis.com",
  ]

  labels = {
    project = "food-label-compliance"
    managed = "terraform"
  }
}

data "google_project" "this" {}

resource "google_project_service" "this" {
  for_each           = toset(local.services)
  service            = each.value
  disable_on_destroy = false
}

resource "google_project_iam_member" "cloudbuild_roles" {
  for_each = toset(["roles/logging.logWriter", "roles/artifactregistry.writer", "roles/storage.objectViewer"])
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${data.google_project.this.number}-compute@developer.gserviceaccount.com"

  depends_on = [google_project_service.this]
}
