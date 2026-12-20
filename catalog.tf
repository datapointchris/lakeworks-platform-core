# One Glue database per (domain team, layer). The catalog is where the layer boundary is actually
# drawn — a grant, a query and a job all address a table through it, which is why the buckets do
# not need to be split per layer as well.
#
# `raw` has no database on purpose. It holds whatever the source gave, in whatever shape it
# arrived, and a schema over it would be a claim nothing enforces.

locals {
  # `platform` is not a domain team with a medallion stack of its own, so it is filtered out of the
  # domain-by-layer product. It stays in var.domains because it is a valid tag value for cost
  # attribution.
  catalog_domains = [for domain in var.domains : domain if domain != "platform"]

  # Keyed `{domain}_{layer}` to match the database name's own separator. The key is what every
  # resource below is addressed by, so it appears in state, in plan output and in the SSM path. Each
  # key also has a layer-scoped instance of `module.naming` in providers.tf.
  #
  # `platform_gold` holds the conformed dimensions and vocabularies that the platform owns and
  # every domain joins to. They are gold tables only, so platform gets that one database.
  catalog_databases = merge(
    {
      for pair in setproduct(local.catalog_domains, var.layers) :
      "${pair[0]}_${pair[1]}" => {
        domain = pair[0]
        layer  = pair[1]
      }
    },
    { platform_gold = { domain = "platform", layer = "gold" } },
  )
}

resource "aws_glue_catalog_database" "this" {
  for_each = local.catalog_databases

  name        = module.naming[each.key].glue_database
  description = "${each.value.layer} tables for the ${each.value.domain} domain."

  # Points at the layer's warehouse prefix, so a CREATE TABLE that names no location still lands
  # where Iceberg owns the paths rather than at the bucket root.
  location_uri = "s3://${aws_s3_bucket.lake.id}/${module.naming[each.key].warehouse_prefix}"

  # The provider's default_tags are the platform instance's, which would attribute every database
  # to `platform` with no layer. These resources belong to a domain and a layer, and the cost and
  # ownership model reads those two tags. Resource tags win over default_tags on a shared key.
  tags = module.naming[each.key].tags

  # Pipeline jobs create the tables inside, and deleting a database deletes its tables with it. A
  # plan shows only the database, so the guard sits here.
  lifecycle {
    prevent_destroy = true
  }
}
