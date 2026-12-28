# Hermes — Phase 1 Infrastructure

Spot-only Graviton ASG in `ap-south-1` across three AZs (`ap-south-1b`/`1c`/`1a`,
`capacity-optimized`), `/data` snapshot-backed (each boot restores the newest
`hermes-data-snapshot` into a fresh volume in the AZ the ASG chose), no inbound
access (SSM Session Manager for shell, Tailscale for the dashboard),
spot-interruption plumbing (EventBridge → SQS + ASG lifecycle hook).
The Go interruption consumer is Phase 1 step 6 (next).

## One-time setup

### 1. terraform.tfvars

```sh
cp terraform.tfvars.example terraform.tfvars
# set hermes_dashboard_password -- the only value that is itself a secret
```

### 2. Apply + seed the secrets

```sh
terraform init
terraform apply
```

Terraform creates every SSM parameter as a *shell* with a placeholder value
(`ignore_changes = [value]`, so Terraform never manages the real value). Push the
real values out-of-band, e.g.:

```sh
aws ssm put-parameter \
  --region ap-south-1 \
  --name '/hermes/fireworks/api_key' \
  --type SecureString \
  --key-id alias/hermes-secrets \
  --overwrite \
  --value '<fireworks api key>'
# ...and the rest: /hermes/mcp/* and /hermes/tailscale/auth_key
```

Then cycle the ASG so the first instance boots with the real values:

```sh
aws autoscaling start-instance-refresh \
  --region ap-south-1 \
  --auto-scaling-group-name hermes-asg
```

The values now exist only in SSM (encrypted with the project CMK). They never
enter Terraform state, tfvars, the repo, or any local file.

## Access (Phase 1 exit criteria)

The security group has **no ingress rules** and ufw allows only the Tailscale
interface: there is no open port and no SSH key pair. Two outbound-initiated
paths in:

```sh
# shell: SSM Session Manager (no key pair, no open port)
aws ssm start-session --region ap-south-1 --target <instance-id>

# dashboard: over Tailscale
open http://hermes-box.<tailnet>.ts.net:9119
```

On the box, confirm the persistent volume mounted:

```sh
df -h /data                      # ext4 on the attached EBS volume
```

**EBS persistence test:** write a marker, kill the instance, confirm it
survives the replacement:

```sh
aws ssm start-session --region ap-south-1 --target <instance-id>
#   in the session:  echo alive > /data/marker && cat /data/marker
aws autoscaling terminate-instance-in-auto-scaling-group \
  --instance-id <id> --no-should-decrement-desired-capacity
# wait for the replacement, then read the marker back the same way -> alive
```

## Tailscale (dashboard access)

With WireGuard retired there is no inbound port and no SSH key: SSM Session
Manager covers shell access, and Tailscale covers the dashboard. Tailscale needs
no inbound port and no security-group change (NAT traversal + DERP relay), which
is why it replaced WireGuard as the way in.

Provisioning installs Tailscale and rejoins the tailnet on every boot using a
reusable, non-expiring auth key from SSM. Node identity lives on `/data`, so
the same node (and MagicDNS name) survives spot replacement.

One-time setup:

```sh
# 1. Create a reusable, non-expiring auth key in the Tailscale admin console
#    (Settings -> Keys), ideally tagged (e.g. tag:hermes).
# 2. Push it to SSM (same pattern as the other secrets):
aws ssm put-parameter --region ap-south-1 \
  --name '/hermes/tailscale/auth_key' --type SecureString \
  --key-id alias/hermes-secrets --overwrite \
  --value 'tskey-auth-...'
# 3. Apply, then cycle the ASG so the instance rejoins:
terraform apply
aws autoscaling start-instance-refresh \
  --region ap-south-1 --auto-scaling-group-name hermes-asg
```

Connect from the Mac (install Tailscale, same account). The box is reachable at
`hermes-box.<tailnet>.ts.net` (or its `100.x` address). In the Hermes desktop
app: **Settings -> Gateways -> Add -> Remote gateway** ->
`http://hermes-box.<tailnet>.ts.net:9119`, signing in with the dashboard
credentials (`admin` + `hermes_dashboard_password`).

The dashboard binds `0.0.0.0`; ufw allows only the `tailscale0` interface, so
nothing is exposed publicly.

## Custom AMI (fast boot)

Every boot runs the whole of `templates/user_data_body.sh` as cloud-init
user-data, and none of it is cached: on a fresh instance that is **~6 min 50 s**
of userspace boot (`systemd-analyze`), and the installs are almost all of it.

| Phase | What it installs | ~time |
|---|---|---|
| 1 | apt packages, AWS CLI v2, Tailscale, ufw, spot handler | 220 s |
| 2 | Hermes Agent (node, python, uv, ripgrep, ffmpeg, cua-driver, web-UI build) | 160 s |
| 3b / 4 | Session Manager plugin, MCP binaries, SSM secrets + config | 15 s |

`packer/` bakes that stack into an AMI, so a spot replacement only has to
configure the instance (mount `/data`, Tailscale, ufw, secrets,
services) — seconds instead of minutes. The boot script stays the single source
of truth: Packer runs the same script in bake mode (`HERMES_BAKE=1`), and every
install step is guarded on "already present", so a boot from the baked AMI skips
it. On this box that guard turns the whole install phase into a 0.7 s no-op.

### What is baked, and what never is

Baked (all of it on the ephemeral root volume): apt packages, AWS CLI v2,
Tailscale, the Session Manager plugin, `hermes-spot-handler`, the two MCP
binaries, and the whole Hermes install — `~/.hermes/hermes-agent`, the bundled
node/python/uv/ripgrep/ffmpeg/cua-driver, and the built web UI.

Never baked: any secret (the SSM values are still fetched at boot), `/data`
(`HERMES_HOME`, sessions, cron, kanban, the Tailscale node key), the systemd
units, `config.yaml` / `.env` / `SOUL.md`, and the EIP
association. `packer/scripts/cleanup.sh` asserts all of that before
snapshotting and aborts the build if a credential or a boot-path file is present.

### Build the AMI

Needs [Packer](https://developer.hashicorp.com/packer) (`brew install packer`)
and AWS credentials that may create an instance and an AMI — the Hermes instance
role deliberately cannot, so this runs from the Mac.

```sh
packer init packer/
packer build -var "subnet_id=$(terraform output -raw subnet_id)" packer/
```

~5 minutes; it prints the new AMI id. The image is named
`hermes-baked-<timestamp>` and tagged `Project=hermes`.

### Point Terraform at it

```sh
# terraform.tfvars
ami_id = "ami-0123456789abcdef0"
```

```sh
terraform apply
aws autoscaling start-instance-refresh \
  --region ap-south-1 --auto-scaling-group-name hermes-asg
```

`terraform apply` alone updates the launch template but not the running
instance; the ASG refresh is what boots the new AMI. Check
`terraform output launch_template_ami_id` before and `systemd-analyze` on the
box after. Leaving `ami_id = ""` keeps the old behaviour (latest Canonical
Ubuntu 24.04 arm64, full install every boot).

### Re-baking

The AMI pins whatever lives on the root volume — above all the Hermes Agent
release and the MCP binaries. `hermes update` still works on the box, but a spot
replacement resets the root volume to the AMI, so the way to move forward is to
re-bake (and re-run the ASG refresh). Nothing on `/data` is affected.

## Notes / decisions baked in

- **Multi-AZ, snapshot-backed `/data`**: the ASG spans `availability_zone` +
  `extra_availability_zones`. That is only possible because `/data` is no longer
  a long-lived EBS volume (EBS volumes are AZ-scoped): the durable copy is the
  newest completed snapshot of the `hermes-data-snapshot` lineage, which is
  regional. Every boot creates its own volume from it in the launch AZ, and
  snapshots run on a 15-minute timer plus on spot interruption (the spot
  handler's `/usr/local/bin/hermes-shutdown`). See "Multi-AZ /data" below for
  the measured numbers and the one-time migration.
- **Spot only**: `on_demand_percentage_above_base_capacity = 0`. Full spot
  drought = agent offline, no on-demand surprise bill (per plan).
- **EIP** is associated in `user_data`, not by Terraform, so it re-binds after
  every spot replacement. It is no longer an inbound endpoint (nothing is
  exposed); it just keeps the instance's public address stable.
- **First boot** formats `/data`. Every later boot mounts the existing fs.
- **Access**: SSM Session Manager is the only shell path and Tailscale the only
  path to the dashboard. Both are outbound-initiated, so no port is ever open and
  no SSH key is installed.

## Multi-AZ /data (snapshot lineage)

EBS volumes are AZ-scoped, so a long-lived data volume pins the ASG to one AZ.
`/data` is therefore snapshot-backed:

- **Durable copy** = the newest completed snapshot tagged
  `Name=hermes-data-snapshot` (snapshots are regional).
- **Boot**: picks the newest snapshot (waits up to `data_snapshot_wait_seconds`,
  300 s, while it is still `pending` — a volume can only be created from a
  `completed` snapshot), creates a volume in the launch AZ with
  `--volume-initialization-rate 300`, attaches it at `/dev/sdf`, mounts it.
  It **refuses to boot** (`exit 1`) if no usable snapshot exists while
  `hermes-data` volumes do — the guard against starting on an empty `/data` and
  writing over the lineage.
- **Snapshots**: `hermes-data-snapshot.timer` every
  `data_snapshot_interval_minutes` (15), skipping a round while a snapshot is
  pending (stacked snapshots queue at 0%) and pruning to
  `data_snapshot_retention_minutes` (60 — the last hour, ~4 snapshots)
  older than that; plus the spot handler's
  `SHUTDOWN_CMD` (`/usr/local/bin/hermes-shutdown`), which stops
  `hermes-gateway` + `hermes-dashboard`, syncs, snapshots and waits up to 90 s.
- **Cleanup**: any unattached `hermes-data` volume is deleted at boot.

### Measured (40 GiB gp3, 28 GB used, ap-south-1, 2026-12)

| Step | Time |
|---|---|
| `create-snapshot` API call | 0.9–1.05 s |
| first (full) snapshot → `completed` | 34.1 min (42.9 GB full size) |
| incremental, ~230 MB changed | 44.3 s |
| incremental, 100 MB changed | 76.8 s |
| incremental, near-zero delta | 34.1 s |
| `create-volume` from snapshot → `available` (any AZ) | 3.5–3.6 s |
| attach → device node | 3.1 s |
| mount | 0.02 s |
| cold (first-touch) read | 22 MB/s (711 MB/s once warm) |

Live write rate on `/data` is ~7 MB/min (~100 MB per 15-minute window). The
provisioned initialization rate is what keeps the first minutes after a
replacement fast; it costs ~$0.31 per created volume.

### Migration (one-time, from the single-AZ volume)

1. Snapshot the live volume and tag it:
   ```sh
   VOL=$(aws ec2 describe-volumes --region ap-south-1 \
     --filters Name=tag:Name,Values=hermes-data Name=status,Values=in-use \
     --query 'Volumes[0].VolumeId' --output text)
   SNAP=$(aws ec2 create-snapshot --region ap-south-1 --volume-id "$VOL" \
     --description 'hermes-data seed' \
     --tag-specifications 'ResourceType=snapshot,Tags=[{Key=Name,Value=hermes-data-snapshot}]' \
     --query SnapshotId --output text)
   aws ec2 wait snapshot-completed --region ap-south-1 --snapshot-ids "$SNAP"   # ~35 min
   ```
2. Drop the volume from state (the resource is gone from the config and was
   `prevent_destroy`) and apply — extra AZ subnets, instance-role permissions,
   wider `vpc_zone_identifier`:
   ```sh
   terraform state rm aws_ebs_volume.data
   terraform apply
   ```
   No KMS key-policy change is needed: the ec2 via-service `kms:CreateGrant` /
   `kms:Decrypt` grants in `iam.tf` were verified against the encrypted volume.
3. Cycle the ASG so the new instance boots on the seed snapshot:
   ```sh
   aws autoscaling start-instance-refresh --region ap-south-1 \
     --auto-scaling-group-name hermes-asg
   ```
4. The old volume (and any other unattached `hermes-data` volume) is deleted by
   the new boot. Keep the seed snapshot until the new box is confirmed healthy —
   it is what the next boot restores from.

## Publishing this repo

Safe to commit: all `.tf` files, `templates/`, `packer/`,
`terraform.tfvars.example`, `.gitignore`, `.terraform.lock.hcl`.

Never committed (gitignored): `terraform.tfvars`, `*.tfstate*`, `*.key`,
`.terraform/`.

Secret handling guarantees:
- No key material is stored in the repo or in Terraform state: every credential
  is an SSM `SecureString` parameter created as a shell by Terraform and filled
  out-of-band.
- The CMK key policy restricts `kms:Decrypt` to the instance role, and only
  when called via SSM (`kms:ViaService`). An IAM admin who reads an SSM
  parameter without a separate KMS grant gets ciphertext.
- Terraform state holds no plaintext secret. State is still gitignored because
  it exposes resource attributes (ARNs, IPs) you needn't publish.

## Secret pattern for later phases

Fireworks API key (Phase 2) and MCP credentials (Phase 4) follow the same rule:
never let Terraform manage the value. For each, create the parameter shell with
`ignore_changes = [value]` and push the real value via `aws ssm put-parameter`
(or AWS Secrets Manager). The instance reads them at runtime through its IAM
role. Nothing sensitive touches tfvars, state, or the repo.
