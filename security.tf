resource "aws_security_group" "hermes" {
  # A generated name, not a fixed one: `description` is ForceNew, so any change
  # to it replaces the group — and with a fixed name the replacement's create
  # collides with the still-existing group (`InvalidGroup.Duplicate`), because
  # the launch template's create_before_destroy forces create-then-destroy.
  # The `Name` tag stays stable so the console reads the same.
  name_prefix = "${var.project}-sg-"
  description = "Hermes agent: no inbound, all outbound"
  vpc_id      = aws_vpc.hermes.id

  # No ingress rules. The box is reached only through outbound-initiated
  # paths: SSM Session Manager (shell) and Tailscale (dashboard). The SG is
  # kept because the launch template and ENI reference it.

  # All outbound (for EC2 API calls, SSM, SQS, S3, Fireworks, etc.)
  egress {
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project}-sg" }
}
