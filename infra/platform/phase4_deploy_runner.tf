resource "aws_s3_object" "phase4_service_deploy_script" {
  bucket = "fiap-tfstate-456687462806"
  key    = "fiap/platform/scripts/deploy_phase4_service.py"
  source = "${path.module}/scripts/deploy_phase4_service.py"
  etag   = filemd5("${path.module}/scripts/deploy_phase4_service.py")
}

resource "aws_cloudwatch_log_group" "phase4_service_deploy" {
  name              = "/aws/codebuild/fiap-phase4-service-deploy"
  retention_in_days = 14
}

resource "aws_iam_role" "phase4_service_deploy" {
  name               = "fiap-phase4-service-deploy"
  assume_role_policy = data.aws_iam_policy_document.codebuild_assume.json
}

resource "aws_iam_role_policy" "phase4_service_deploy" {
  name = "fiap-phase4-service-deploy"
  role = aws_iam_role.phase4_service_deploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = [
          "${aws_cloudwatch_log_group.phase4_service_deploy.arn}",
          "${aws_cloudwatch_log_group.phase4_service_deploy.arn}:*"
        ]
      },
      {
        Effect   = "Allow", Action = ["s3:GetObject"]
        Resource = "arn:aws:s3:::fiap-tfstate-456687462806/${aws_s3_object.phase4_service_deploy_script.key}"
      },
      {
        Effect   = "Allow", Action = ["secretsmanager:GetSecretValue"]
        Resource = "arn:aws:secretsmanager:${var.region}:456687462806:secret:fiap/develop/postgres-ms-os-*"
      },
      {
        Effect   = "Allow", Action = ["eks:DescribeCluster"]
        Resource = aws_eks_cluster.main.arn
      },
      {
        Effect = "Allow"
        Action = [
          "ec2:CreateNetworkInterface", "ec2:DeleteNetworkInterface",
          "ec2:DescribeDhcpOptions", "ec2:DescribeNetworkInterfaces",
          "ec2:DescribeSubnets", "ec2:DescribeSecurityGroups", "ec2:DescribeVpcs"
        ]
        Resource = "*"
      },
      {
        Effect   = "Allow", Action = ["ec2:CreateNetworkInterfacePermission"]
        Resource = "arn:aws:ec2:${var.region}:456687462806:network-interface/*"
        Condition = {
          StringEquals = { "ec2:AuthorizedService" = "codebuild.amazonaws.com" }
          ArnEquals    = { "ec2:Subnet" = [for id in aws_subnet.private[*].id : "arn:aws:ec2:${var.region}:456687462806:subnet/${id}"] }
        }
      }
    ]
  })
}

resource "aws_eks_access_entry" "phase4_service_deploy" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = aws_iam_role.phase4_service_deploy.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "phase4_service_deploy" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = aws_iam_role.phase4_service_deploy.arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"
  access_scope {
    type       = "namespace"
    namespaces = ["develop"]
  }
  depends_on = [aws_eks_access_entry.phase4_service_deploy]
}

resource "aws_codebuild_project" "phase4_service_deploy" {
  name         = "fiap-phase4-service-deploy"
  description  = "Deploy the approved ms-os digest into the develop namespace"
  service_role = aws_iam_role.phase4_service_deploy.arn

  artifacts { type = "NO_ARTIFACTS" }

  environment {
    compute_type                = "BUILD_GENERAL1_SMALL"
    image                       = "aws/codebuild/standard:7.0"
    type                        = "LINUX_CONTAINER"
    image_pull_credentials_type = "CODEBUILD"
  }

  source {
    type = "NO_SOURCE"
    buildspec = yamlencode({
      version = "0.2"
      phases = {
        install = { commands = local.runner_install_commands }
        pre_build = { commands = [
          "aws eks update-kubeconfig --name ${aws_eks_cluster.main.name} --region ${var.region}"
        ] }
        build = { commands = [
          "aws s3 cp s3://fiap-tfstate-456687462806/${aws_s3_object.phase4_service_deploy_script.key} /tmp/deploy_phase4_service.py",
          "python3 /tmp/deploy_phase4_service.py"
        ] }
      }
    })
  }

  vpc_config {
    vpc_id             = aws_vpc.main.id
    subnets            = aws_subnet.private[*].id
    security_group_ids = [aws_security_group.codebuild_deploy.id]
  }

  logs_config {
    cloudwatch_logs {
      status     = "ENABLED"
      group_name = aws_cloudwatch_log_group.phase4_service_deploy.name
    }
  }

  concurrent_build_limit = 1
  build_timeout          = 15
  queued_timeout         = 15
  tags                   = { Name = "fiap-phase4-service-deploy" }
}

output "phase4_service_deploy_project_name" {
  value = aws_codebuild_project.phase4_service_deploy.name
}
