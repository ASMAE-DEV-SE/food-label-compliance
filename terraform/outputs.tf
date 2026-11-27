output "collect_function_url" {
  value = google_cloudfunctions2_function.collect.service_config[0].uri
}

output "landing_bucket" {
  value = google_storage_bucket.landing.name
}

output "landing_tables" {
  value = { for k, t in google_bigquery_table.landing : k => "${var.project_id}.${t.dataset_id}.${t.table_id}" }
}

output "airflow_uri" {
  value = var.enable_composer ? google_composer_environment.this[0].config[0].airflow_uri : null
}
