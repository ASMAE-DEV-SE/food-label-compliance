variable "project_id" {
  type        = string
  description = "gcp project that hosts the pipeline"
}

variable "region" {
  type    = string
  default = "europe-west1"
}

variable "bq_location" {
  type    = string
  default = "EU"
}

variable "llm_base_url" {
  type        = string
  description = "openai-compatible endpoint serving an open-weight model (self-hosted ollama, vllm, or a hosted provider)"
}

variable "llm_model" {
  type    = string
  default = "qwen2.5:7b"
}

variable "max_llm_calls" {
  type    = number
  default = 150
}

variable "enable_composer" {
  type        = bool
  default     = false
  description = "cloud composer is billed while it exists: keep false until the demo"
}

variable "composer_image" {
  type    = string
  default = "composer-3-airflow-2.10.5"
}
