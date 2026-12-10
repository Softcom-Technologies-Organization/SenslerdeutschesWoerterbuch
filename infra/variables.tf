variable "approver" {
  description = "Email address of the person approving changes, written to the Approver tag. Set through TF_VAR_approver (the TF_APPROVER secret in GitHub) so it isn't kept in this public repository."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+$", var.approver))
    error_message = "approver must be an email address."
  }
}

variable "alert_email" {
  description = "Email address of the team's Teams channel that receives Azure alerts. Set through TF_VAR_alert_email (the TF_ALERT_EMAIL secret in GitHub) so it isn't kept in this public repository."
  type        = string
  nullable    = false
  # Hidden in plan and apply output, which is in the public job logs.
  sensitive = true

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be an email address."
  }
}
