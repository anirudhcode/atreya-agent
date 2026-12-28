resource "aws_iam_role" "instance" {
  name = "${var.project}-instance-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Action = "sts:AssumeRole"
      }
    ]
  })

  tags = { Name = "${var.project}-instance-role" }
}

resource "aws_iam_role_policy" "instance" {
  name = "${var.project}-instance-policy"
  role = aws_iam_role.instance.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # /data is snapshot-backed: the boot creates a volume in this instance's
      # AZ from the newest snapshot, attaches it, and deletes volumes that were
      # left behind; the timers/drain script snapshot that volume.
      {
        Effect = "Allow"
        Action = [
          "ec2:AttachVolume",
          "ec2:DescribeVolumes",
          "ec2:DescribeInstances",
          "ec2:CreateVolume",
          "ec2:DeleteVolume",
          "ec2:CreateSnapshot",
          "ec2:DescribeSnapshots",
          "ec2:DeleteSnapshot",
          "ec2:CreateTags",
        ]
        Resource = "*"
      },
      # EIP association (stable public IP; retained after the WG retirement)
      {
        Effect = "Allow"
        Action = [
          "ec2:AssociateAddress",
          "ec2:DescribeAddresses",
        ]
        Resource = "*"
      },
      # SSM GetParameter: Fireworks API key, MCP + gateway credentials
      {
        Effect = "Allow"
        Action = [
          "ssm:GetParameter",
        ]
        Resource = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter/${var.project}/*"
      },
      # KMS Decrypt for SSM (restricted by key policy to ViaService=ssm)
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
        ]
        Resource = aws_kms_key.secrets.arn
      },
      # /data volumes are encrypted: creating a volume from an encrypted
      # snapshot — and snapshotting an encrypted volume — makes EBS take a
      # grant on the key, so the caller needs kms:CreateGrant + kms:Decrypt via
      # the EC2 service. A no-op when the key is the AWS-managed aws/ebs key;
      # if the account's EBS default is a customer-managed key, its key policy
      # must also allow the instance role (see README).
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
          "kms:CreateGrant",
          "kms:DescribeKey",
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "kms:ViaService" = "ec2.${var.region}.amazonaws.com"
          }
        }
      },
      # Spot interruption: SQS queue polling
      {
        Effect = "Allow"
        Action = [
          "sqs:ReceiveMessage",
          "sqs:DeleteMessage",
          "sqs:GetQueueAttributes",
        ]
        Resource = aws_sqs_queue.spot_interruption.arn
      },
      # ASG lifecycle hook completion
      {
        Effect = "Allow"
        Action = [
          "autoscaling:CompleteLifecycleAction",
          "autoscaling:RecordLifecycleActionHeartbeat",
          "autoscaling:DescribeAutoScalingInstances",
        ]
        Resource = "*"
      },
    ]
  })
}

# Shell access: SSM Session Manager (the only interactive path)
resource "aws_iam_role_policy_attachment" "ssm_managed_instance_core" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "instance" {
  name = "${var.project}-instance-profile"
  role = aws_iam_role.instance.name
}
