# Two buckets, not one per layer. Lake Formation grants at table granularity anyway, so a bucket per
# layer multiplies the policy surface for a boundary the catalog already draws. Splitting data from
# operations is the split that pays: one policy can be strict and the other permissive.

resource "aws_s3_bucket" "lake" {
  bucket = module.naming["platform"].lake_bucket

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket" "ops" {
  bucket = module.naming["platform"].ops_bucket
}

resource "aws_s3_bucket_versioning" "lake" {
  bucket = aws_s3_bucket.lake.id
  versioning_configuration {
    status = "Enabled"
  }
}

locals {
  # Every bucket above, with what differs between them. The lifecycle below is written once and
  # applied to each entry. The bucket resources stay apart because prevent_destroy takes only a literal.
  #
  # `expiring_prefixes` is the one place each prefix and its expiry are spelled. The lifecycle
  # filters read it, and ssm.tf publishes each prefix for the jobs that write under it.
  buckets = {
    lake = {
      id = aws_s3_bucket.lake.id

      # `tmp/` is scratch a job writes mid-run and never reads again. Without an expiry it
      # accumulates silently, because nothing downstream ever lists it.
      expiring_prefixes = {
        tmp = { prefix = "tmp/", days = 7 }
      }
    }

    ops = {
      id = aws_s3_bucket.ops.id

      # Athena writes a result set for every query, including the ones nobody keeps. This is the
      # single most common source of unnoticed S3 growth on a data platform.
      expiring_prefixes = {
        athena_results  = { prefix = "athena-results/", days = 30 }
        terraform_plans = { prefix = "terraform-plans/", days = 30 }
      }
    }
  }
}

# The encryption and public-access block name each bucket by a literal reference, one resource per
# bucket. Trivy links one of these to its bucket only through that reference. Under for_each it
# links neither, so the CI scan reports each bucket's public-access block as missing.
resource "aws_s3_bucket_server_side_encryption_configuration" "lake" {
  bucket = aws_s3_bucket.lake.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "ops" {
  bucket = aws_s3_bucket.ops.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "lake" {
  bucket                  = aws_s3_bucket.lake.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_public_access_block" "ops" {
  bucket                  = aws_s3_bucket.ops.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  for_each = local.buckets

  bucket = each.value.id

  dynamic "rule" {
    for_each = each.value.expiring_prefixes

    content {
      id     = "expire-${replace(rule.key, "_", "-")}"
      status = "Enabled"

      filter {
        prefix = rule.value.prefix
      }

      expiration {
        days = rule.value.days
      }
    }
  }

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# Each bucket's lifecycle is addressed by its key in local.buckets, so these carry the existing
# objects onto that address rather than destroying and recreating them.
moved {
  from = aws_s3_bucket_lifecycle_configuration.lake
  to   = aws_s3_bucket_lifecycle_configuration.this["lake"]
}

moved {
  from = aws_s3_bucket_lifecycle_configuration.ops
  to   = aws_s3_bucket_lifecycle_configuration.this["ops"]
}
