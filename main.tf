# The module makes no providers: the caller passes aws, in the region of
# every resource but CloudFront, and aws.global in us-east-1, where CloudFront
# and its certificate live (see README).
data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

locals {
  name       = var.name
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  web_bucket = "${local.name}-web-${local.account_id}"

  # Mail is on with a sender address. Without one (the demo) a run does
  # everything but send, and nothing is made in SES.
  mail          = var.sender_address != ""
  sender_domain = local.mail ? split("@", var.sender_address)[1] : ""

  # The page on its own domain, or on the CloudFront address without one.
  custom_domain = var.domain_name != ""
  site_url      = local.custom_domain ? "https://${var.domain_name}" : "https://${aws_cloudfront_distribution.web.domain_name}"

  reset = var.reset_delay_hours > 0

  # The version of this deployment: the newest entry of CHANGELOG.md.
  version = regex("(?m)^## (v[0-9]+\\.[0-9]+\\.[0-9]+)(?:\\s|$)", file("${path.module}/CHANGELOG.md"))[0]

  # The model behind the inference profile: eu.amazon.x -> amazon.x.
  ai_base_model = replace(var.ai_model, "/^[a-z]+\\./", "")

  # The Python of the functions; the layer is built for the same one. Their
  # imports are lazy (PEP 810): a module loads when first used, so a cold
  # start skips the modules a request does not need.
  python              = "3.15"
  python_lazy_imports = "all"

  # Known before the function exists, so that its policy may let it invoke
  # itself: the tick hands each collection of the queue to its own invocation.
  function_arn = "arn:aws:lambda:${local.region}:${local.account_id}:function:${local.name}"

  csp = join("; ", [
    "default-src 'self'",
    # Only the two libraries of the page, not all of jsDelivr.
    "script-src 'self' https://cdn.jsdelivr.net/npm/amazon-cognito-identity-js@6.3.15/ https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/",
    "style-src 'self'",
    "img-src 'self' data:",
    "connect-src 'self' https://cognito-idp.${local.region}.amazonaws.com",
    "object-src 'none'",
    "base-uri 'self'",
    "form-action 'self'",
    "frame-ancestors 'none'",
  ])
}

# The sender domain is verified in SES outside this stack; this one only
# sends from it.
data "aws_sesv2_email_identity" "sender" {
  count          = local.mail ? 1 : 0
  email_identity = local.sender_domain
}
