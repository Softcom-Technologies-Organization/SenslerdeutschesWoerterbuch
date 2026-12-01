variable "approver" {
  description = "Email address of the person approving changes, written to the Approver tag. Set through TF_VAR_approver (the TF_APPROVER secret in GitHub) so it isn't kept in this public repository."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+$", var.approver))
    error_message = "approver must be an email address."
  }
}
