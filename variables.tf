variable "region" {
  description = "AWS region"
  type        = string
  default     = "ap-south-1"
}

variable "project" {
  description = "Name prefix for all resources"
  type        = string
  default     = "hermes"
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "subnet_cidr" {
  type    = string
  default = "10.20.1.0/24"
}

variable "availability_zone" {
  description = "Primary AZ (the original public subnet). The ASG may also launch in extra_availability_zones; /data is snapshot-backed so no AZ is pinned to a volume any more."
  type        = string
  default     = "ap-south-1b" # aps1-az3; ap-south-1a (aps1-az1) had poor spot placement scores
}

variable "extra_availability_zones" {
  description = <<-EOT
    Additional AZs for the ASG (spot capacity diversity). Each gets its own
    public subnet. Valid because /data is no longer an AZ-pinned volume: every
    boot creates its volume in the AZ it landed in from the newest
    hermes-data-snapshot snapshot, and snapshots are regional.
  EOT
  type        = list(string)
  default     = ["ap-south-1c", "ap-south-1a"]
}

variable "data_snapshot_interval_minutes" {
  description = "Safety-net snapshot cadence for /data (the spot-interruption drain snapshots separately)."
  type        = number
  default     = 15
}

variable "data_snapshot_retention_minutes" {
  description = "How long the /data snapshot lineage is kept: snapshots whose StartTime is older than this are pruned. 60 = the last hour."
  type        = number
  default     = 60
}

variable "data_snapshot_wait_seconds" {
  description = "How long a boot waits for the newest /data snapshot to finish completing before falling back to the newest completed one."
  type        = number
  default     = 300
}

variable "data_volume_initialization_rate_mibps" {
  description = <<-EOT
    EBS Provisioned Rate for Volume Initialization (100-300 MiB/s) applied
    when the boot creates a /data volume from a snapshot. 0 omits it: the
    volume then initializes lazily and first-touch reads run at ~22 MB/s
    (measured) until the blocks are warmed. 300 makes the volume fully
    performant in ~2.5 min and costs ~$0.31 per created volume.
  EOT
  type        = number
  default     = 300
}

variable "data_snapshot_id" {
  description = "DEPRECATED — the /data volume is no longer a Terraform-managed resource. A fresh environment is seeded by tagging one snapshot Name=hermes-data-snapshot (see README, multi-AZ /data)."
  type        = string
  default     = null
}

variable "instance_types" {
  description = "Graviton ARM types for the mixed-instances policy. All 2 vCPU / >= 4 GiB."
  type        = list(string)
  default = [
    "t4g.medium",
    "t4g.large",
    "c6g.large",
    "c7g.large",
    "c8g.large",
    "m6g.large",
    "m7g.large",
    "m8g.large",
    "r6g.large",
    "r7g.large",
    "r8g.large",
  ]
}

variable "root_volume_size" {
  description = "Root (ephemeral) volume size in GB"
  type        = number
  default     = 10
}

variable "data_volume_size" {
  description = "Size of a /data volume created with no snapshot to restore from (a restored volume takes the snapshot's size)."
  type        = number
  default     = 40
}

variable "hermes_dashboard_password" {
  description = "Basic-auth password for the Hermes web dashboard (alphanumeric, no shell special chars). Dashboard is reachable only via Tailscale."
  type        = string
  sensitive   = true
}

variable "tailscale_hostname" {
  description = "Tailnet hostname for this box (its MagicDNS name, e.g. hermes-box)."
  type        = string
  default     = "hermes-box"
}

variable "ami_id" {
  description = <<-EOT
    AMI for the launch template. Leave empty to launch the latest Canonical
    Ubuntu 24.04 arm64 image (every boot then installs the full software stack,
    ~6 minutes). Set it to a "hermes-baked-*" AMI (see packer/) for a boot that
    reuses the pre-installed stack and comes up in well under a minute.
  EOT
  type        = string
  default     = ""
}
