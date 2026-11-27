resource "google_bigquery_dataset" "dbt" {
  for_each = {
    curated   = local.datasets.curated
    snapshots = local.datasets.snapshots
    marts     = local.datasets.marts
  }

  dataset_id                 = each.value
  location                   = var.bq_location
  description                = "dbt ${each.key} layer"
  delete_contents_on_destroy = true
  labels                     = local.labels

  depends_on = [google_project_service.this]
}

resource "google_service_account" "composer" {
  account_id   = "${local.prefix}-composer-sa"
  display_name = "food label compliance orchestrator"
}

resource "google_project_iam_member" "composer_roles" {
  for_each = toset(["roles/composer.worker", "roles/bigquery.jobUser"])
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.composer.email}"
}

resource "google_bigquery_dataset_iam_member" "composer_reads_landing" {
  dataset_id = google_bigquery_dataset.landing.dataset_id
  role       = "roles/bigquery.dataViewer"
  member     = "serviceAccount:${google_service_account.composer.email}"
}

resource "google_bigquery_dataset_iam_member" "composer_writes_dbt" {
  for_each   = google_bigquery_dataset.dbt
  dataset_id = each.value.dataset_id
  role       = "roles/bigquery.dataEditor"
  member     = "serviceAccount:${google_service_account.composer.email}"
}

resource "google_cloud_run_service_iam_member" "composer_invokes_collect" {
  location = google_cloudfunctions2_function.collect.location
  service  = google_cloudfunctions2_function.collect.name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.composer.email}"
}

resource "google_composer_environment" "this" {
  count  = var.enable_composer ? 1 : 0
  name   = "${local.prefix}-composer"
  region = var.region
  labels = local.labels

  config {
    software_config {
      image_version = var.composer_image
      env_variables = {
        PIPELINE_BACKEND     = "gcp"
        COLLECT_FUNCTION_URL = google_cloudfunctions2_function.collect.service_config[0].uri
        GCP_PROJECT_ID       = var.project_id
        GCP_REGION           = var.region
        DBT_PROJECT_DIR      = "/home/airflow/gcs/data/dbt"
        MAX_LLM_MINUTES      = "45"
        MAX_LLM_CALLS        = tostring(var.max_llm_calls)
      }
    }

    environment_size = "ENVIRONMENT_SIZE_SMALL"

    node_config {
      service_account = google_service_account.composer.email
    }
  }

  depends_on = [google_project_iam_member.composer_roles]
}

locals {
  dbt_root  = "${path.module}/../transformation/dbt"
  dbt_files = var.enable_composer ? [for f in fileset(local.dbt_root, "**") : f if !startswith(f, "target/") && !startswith(f, "logs/") && !startswith(f, "dbt_packages/")] : []
  dags_dir  = var.enable_composer ? trimsuffix(google_composer_environment.this[0].config[0].dag_gcs_prefix, "/dags") : ""
}

resource "google_storage_bucket_object" "dag" {
  count  = var.enable_composer ? 1 : 0
  bucket = split("/", replace(local.dags_dir, "gs://", ""))[0]
  name   = "dags/food_label_pipeline.py"
  source = "${path.module}/../transformation/dags/food_label_pipeline.py"
}

resource "google_storage_bucket_object" "dbt" {
  for_each = toset(local.dbt_files)
  bucket   = split("/", replace(local.dags_dir, "gs://", ""))[0]
  name     = "data/dbt/${each.value}"
  source   = "${local.dbt_root}/${each.value}"
}
