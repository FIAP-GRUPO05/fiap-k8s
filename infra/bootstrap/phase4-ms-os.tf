resource "aws_ecr_repository" "ms_os" {
  name                 = "ms-os"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = false

  encryption_configuration {
    encryption_type = "AES256"
  }

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = { Service = "ms-os" }
}

resource "aws_iam_role" "github_ms_os_deploy" {
  name = "fiap-gh-deploy-ms-os"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:${local.github_organization}@${local.github_owner_id}/ms-os@${local.repositories["ms-os"]}:ref:refs/heads/develop"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "github_ms_os_deploy" {
  name = "fiap-ms-os-publish-and-deploy"
  role = aws_iam_role.github_ms_os_deploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = "*" },
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability", "ecr:CompleteLayerUpload",
          "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:PutImage",
          "ecr:DescribeImages", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"
        ]
        Resource = aws_ecr_repository.ms_os.arn
      },
      {
        Effect = "Allow"
        Action = ["codebuild:StartBuild", "codebuild:BatchGetBuilds"]
        Resource = [
          "arn:aws:codebuild:sa-east-1:456687462806:project/fiap-phase4-service-deploy",
          "arn:aws:codebuild:sa-east-1:456687462806:build/fiap-phase4-service-deploy:*"
        ]
      }
    ]
  })
}
