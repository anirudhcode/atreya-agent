# /data is snapshot-backed, NOT a long-lived EBS volume.
#
# EBS volumes are AZ-scoped: one volume pins the ASG to one AZ. The durable copy
# of /data is the newest completed snapshot of the hermes-data-snapshot lineage,
# which is regional. Every boot creates a volume from it in the AZ the ASG
# landed in, then attaches and mounts it; snapshots run on a timer and on spot
# interruption (see templates/user_data_body.sh). Terraform therefore manages
# no data volume any more.

resource "aws_eip" "hermes" {
  domain = "vpc"

  tags = { Name = "${var.project}-eip" }

  depends_on = [aws_internet_gateway.hermes]
}
