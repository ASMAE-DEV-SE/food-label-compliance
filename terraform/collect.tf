resource "google_storage_bucket" "landing" {
  name                        = "${var.project_id}-${local.pipeline.landing.bucket_suffix}"
  location                    = var.region
  uniform_bucket_level_access = true
  force_destroy               = true
  labels                      = local.labels

  lifecycle_rule {
    condition { age = 365 }
    action {
      type          = "SetStorageClass"
      storage_class = "COLDLINE"
    }
  }

  depends_on = [google_project_service.this]
}

resource "google_storage_bucket" "function_source" {
  name                        = "${var.project_id}-${local.prefix}-fn-source"
  location                    = var.region
  uniform_bucket_level_access = true
  force_destroy               = true
  labels                      = local.labels
}

resource "google_bigquery_dataset" "landing" {
  dataset_id                 = local.datasets.landing
  location                   = var.bq_location
  description                = "raw open food facts listings and llm enrichment, append only"
  delete_contents_on_destroy = true
  labels                     = local.labels

  depends_on = [google_project_service.this]
}

resource "google_bigquery_table" "landing" {
  for_each = local.tables

  dataset_id          = google_bigquery_dataset.landing.dataset_id
  table_id            = each.key
  description         = each.value.description
  deletion_protection = false
  clustering          = each.value.clustering
  labels              = local.labels

  schema = jsonencode([
    for c in each.value.schema : {
      name = c.name
      type = c.type
      mode = try(c.mode, "NULLABLE")
    }
  ])

  time_partitioning {
    type  = "DAY"
    field = each.value.partition_field
  }
}

resource "google_service_account" "collect" {
  account_id   = "${local.prefix}-collect-sa"
  display_name = "food label compliance collect function"
}

resource "google_storage_bucket_iam_member" "collect_landing" {
  bucket = google_storage_bucket.landing.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.collect.email}"
}

resource "google_bigquery_dataset_iam_member" "collect_landing" {
  dataset_id = google_bigquery_dataset.landing.dataset_id
  role       = "roles/bigquery.dataEditor"
  member     = "serviceAccount:${google_service_account.collect.email}"
}

resource "google_project_iam_member" "collect_jobs" {
  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = "serviceAccount:${google_service_account.collect.email}"
}

resource "google_secret_manager_secret" "llm_api_key" {
  secret_id = "${local.prefix}-llm-api-key"
  labels    = local.labels

  replication {
    auto {}
  }

  depends_on = [google_project_service.this]
}

resource "google_secret_manager_secret_version" "llm_api_key_placeholder" {
  secret      = google_secret_manager_secret.llm_api_key.id
  secret_data = "replace-me"

  lifecycle {
    ignore_changes = [secret_data]
  }
}

resource "google_secret_manager_secret_iam_member" "collect_reads_key" {
  secret_id = google_secret_manager_secret.llm_api_key.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.collect.email}"
}

data "archive_file" "collect_source" {
  type        = "zip"
  source_dir  = "${path.module}/../collect"
  output_path = "${path.module}/.build/collect.zip"
  excludes    = ["__pycache__", ".env", "tests"]
}

resource "google_storage_bucket_object" "collect_source" {
  name   = "collect-${data.archive_file.collect_source.output_md5}.zip"
  bucket = google_storage_bucket.function_source.name
  source = data.archive_file.collect_source.output_path
}

resource "google_cloudfunctions2_function" "collect" {
  name     = "${local.prefix}-collect-labels"
  location = var.region
  labels   = local.labels

  build_config {
    runtime     = "python312"
    entry_point = "collect_http"
    source {
      storage_source {
        bucket = google_storage_bucket.function_source.name
        object = google_storage_bucket_object.collect_source.name
      }
    }
  }

  service_config {
    available_memory      = "1Gi"
    timeout_seconds       = 3600
    max_instance_count    = 1
    ingress_settings      = "ALLOW_ALL"
    service_account_email = google_service_account.collect.email

    environment_variables = {
      PIPELINE_BACKEND = "gcp"
      GCP_PROJECT_ID   = var.project_id
      LANDING_BUCKET   = google_storage_bucket.landing.name
      LLM_BASE_URL     = var.llm_base_url
      LLM_MODEL        = var.llm_model
    }

    secret_environment_variables {
      key        = "LLM_API_KEY"
      project_id = var.project_id
      secret     = google_secret_manager_secret.llm_api_key.secret_id
      version    = "latest"
    }
  }

  depends_on = [
    google_project_iam_member.cloudbuild_roles,
    google_secret_manager_secret_iam_member.collect_reads_key,
  ]
}
