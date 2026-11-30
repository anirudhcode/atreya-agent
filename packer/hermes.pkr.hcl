# Builds the "hermes-baked" AMI: the Canonical Ubuntu 24.04 arm64 base with the
# whole software stack from templates/user_data_body.sh pre-installed, so a spot
# replacement boots in seconds instead of re-running ~6 minutes of installs.
#
# Run from the repository root:
#
#   packer init packer/
#   packer build -var "subnet_id=$(terraform output -raw subnet_id)" packer/
#
# See the "Custom AMI (fast boot)" section of README.md for the full workflow.

packer {
  required_version = ">= 1.9.0"

  required_plugins {
    amazon = {
      version = ">= 1.3.0"
      source  = "github.com/hashicorp/amazon"
    }
  }
}

variable "region" {
  description = "AWS region. Must match the Terraform region (the AMI is regional)."
  type        = string
  default     = "ap-south-1"
}

variable "subnet_id" {
  description = "Public subnet for the build instance. Get it with `terraform output -raw subnet_id`."
  type        = string
}

variable "instance_type" {
  description = "Build instance type. ARM64 (Graviton), 8 GB RAM is comfortable for the web-UI build."
  type        = string
  default     = "m7g.large"
}

variable "ami_prefix" {
  description = "AMI name prefix. The build appends a timestamp."
  type        = string
  default     = "hermes-baked"
}

variable "root_volume_size" {
  description = "Root volume size in GB. Must be <= var.root_volume_size in Terraform (the launch template sets 10)."
  type        = number
  default     = 10
}

variable "associate_public_ip" {
  description = "Give the build instance a public IP so it can reach apt/GitHub/npm. Requires a public subnet."
  type        = bool
  default     = true
}

source "amazon-ebs" "hermes" {
  region        = var.region
  instance_type = var.instance_type
  ssh_username  = "ubuntu"

  # Same base image as data.aws_ami.ubuntu in launch_template.tf.
  source_ami_filter {
    filters = {
      name                = "ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-arm64-server-*"
      virtualization-type = "hvm"
      root-device-type    = "ebs"
    }
    owners      = ["099720109477"] # Canonical
    most_recent = true
  }

  ami_name = "${var.ami_prefix}-{{timestamp}}"

  subnet_id                   = var.subnet_id
  associate_public_ip_address = var.associate_public_ip

  # Same root layout as the launch template: gp3, /dev/sda1, ephemeral.
  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    delete_on_termination = true
  }

  ami_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    delete_on_termination = true
  }

  tags = {
    Name    = var.ami_prefix
    Project = "hermes"
    BakedBy = "packer"
  }

  snapshot_tags = {
    Name    = var.ami_prefix
    Project = "hermes"
  }
}

build {
  name    = "hermes-baked"
  sources = ["source.amazon-ebs.hermes"]

  # Both scripts are uploaded and then run with an explicit `sudo`. The shell
  # provisioner's default execute_command runs as the SSH user (ubuntu), NOT
  # root — and cleanup.sh needs root for apt, cloud-init and ssh-key work.
  provisioner "file" {
    source      = "${path.root}/../templates/user_data_body.sh"
    destination = "/tmp/hermes_bake.sh"
  }

  provisioner "file" {
    source      = "${path.root}/scripts/cleanup.sh"
    destination = "/home/ubuntu/hermes_cleanup.sh"
  }

  # The image is populated by the same script the box boots from, in bake mode:
  # HERMES_BAKE=1 installs the software stack and exits before any /data mount,
  # SSM secret fetch, config write, or service start.
  provisioner "shell" {
    inline = ["sudo HERMES_BAKE=1 bash /tmp/hermes_bake.sh"]
  }

  provisioner "shell" {
    inline = ["sudo bash /home/ubuntu/hermes_cleanup.sh"]
  }
}
