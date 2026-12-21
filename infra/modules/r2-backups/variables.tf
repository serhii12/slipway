variable "account_id" {
  description = "Cloudflare account ID of the backup account."
  type        = string
}

variable "bucket_name" {
  description = "R2 bucket for the encrypted dumps of one app. Its R2 token is scoped to this bucket only."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "R2 bucket names are 3 to 63 lowercase letters, digits and dashes."
  }
}

variable "lock_days" {
  description = "Days that each object cannot be deleted or overwritten."
  type        = number
  default     = 35

  # The drill runs monthly. A stolen key must not be able to delete a dump
  # that the next drill has not yet seen.
  validation {
    condition     = var.lock_days >= 35
    error_message = "Lock each dump for at least 35 days, so it outlives the next monthly drill."
  }
}

variable "expire_days" {
  description = "Days after which an object is deleted. A lock wins over expiry, so this never deletes a locked dump."
  type        = number
  default     = 42

  validation {
    condition     = var.expire_days >= var.lock_days
    error_message = "Expire dumps no earlier than the lock ends."
  }
}
