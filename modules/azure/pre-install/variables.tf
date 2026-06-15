/**
 * ## Module: azure/pre-install
 * Variables for the pre-install module that handles encryption key management.
 */

variable "name_prefix" {
  description = "Identifier attached to named resources to help them stand out."
  type        = string
}

variable "logscale_namespace" {
  description = "Kubernetes namespace where LogScale is deployed."
  type        = string
  default     = "log"
}

variable "create_namespace" {
  description = "Whether to create the LogScale namespace. Set to false if namespace already exists."
  type        = bool
  default     = true
}

variable "encryption_key_secret_name" {
  description = "Name of the Kubernetes secret for the storage encryption key."
  type        = string
  default     = "logscale-storage-encryption-key"
}

variable "dr_primary_encryption_key" {
  description = "Encryption key from primary cluster for DR recovery. When set, this key is used instead of generating a new one."
  type        = string
  default     = ""
  sensitive   = true
}

variable "storage_account_key" {
  description = "Storage account primary access key for LogScale bucket storage. Required because LogScale does not yet support Azure Workload Identity for storage authentication."
  type        = string
  sensitive   = true
}
