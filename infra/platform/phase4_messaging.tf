locals {
  phase4_topics = {
    os        = "fiap-develop-os-events.fifo"
    billing   = "fiap-develop-billing-events.fifo"
    inventory = "fiap-develop-inventory-events.fifo"
    execution = "fiap-develop-execution-events.fifo"
  }
  phase4_queues = {
    execution_commands = "fiap-develop-execution-commands.fifo"
    saga_results       = "fiap-develop-saga-results.fifo"
    notifications      = "fiap-develop-notifications.fifo"
  }
  phase4_queue_sources = {
    execution_commands = [aws_sns_topic.phase4["os"].arn]
    saga_results = [
      aws_sns_topic.phase4["billing"].arn,
      aws_sns_topic.phase4["inventory"].arn,
      aws_sns_topic.phase4["execution"].arn,
    ]
    notifications = [aws_sns_topic.phase4["os"].arn]
  }
  phase4_subscriptions = {
    execution_commands = {
      topic  = "os", queue = "execution_commands"
      filter = { type = ["ExecucaoSolicitada", "ExecucaoCancelamentoSolicitado"] }
    }
    notifications = {
      topic  = "os", queue = "notifications"
      filter = { eventType = ["service-order.status-changed"] }
    }
    billing_results = {
      topic  = "billing", queue = "saga_results"
      filter = { type = ["OrcamentoCriado", "OrcamentoAprovado", "OrcamentoRecusado", "PagamentoAprovado"] }
    }
    inventory_results = {
      topic  = "inventory", queue = "saga_results"
      filter = { type = ["EstoqueReservado", "EstoqueLiberado"] }
    }
    execution_results = {
      topic  = "execution", queue = "saga_results"
      filter = { type = ["ExecucaoEnfileirada", "ExecucaoIniciada", "ExecucaoConcluida", "ExecucaoCancelada"] }
    }
  }
}

resource "aws_sns_topic" "phase4" {
  for_each = local.phase4_topics

  name                        = each.value
  fifo_topic                  = true
  content_based_deduplication = false
}

resource "aws_sqs_queue" "phase4_dlq" {
  for_each = local.phase4_queues

  name                      = "${trimsuffix(each.value, ".fifo")}-dlq.fifo"
  fifo_queue                = true
  message_retention_seconds = 1209600
}

resource "aws_sqs_queue" "phase4" {
  for_each = local.phase4_queues

  name                       = each.value
  fifo_queue                 = true
  visibility_timeout_seconds = 60
  receive_wait_time_seconds  = 10
  message_retention_seconds  = 345600
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.phase4_dlq[each.key].arn
    maxReceiveCount     = 5
  })
}

resource "aws_sqs_queue_policy" "phase4_sns_delivery" {
  for_each = local.phase4_queues

  queue_url = aws_sqs_queue.phase4[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowOnlyConfiguredSnsTopics"
      Effect    = "Allow"
      Principal = { Service = "sns.amazonaws.com" }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.phase4[each.key].arn
      Condition = {
        ArnEquals    = { "aws:SourceArn" = local.phase4_queue_sources[each.key] }
        StringEquals = { "aws:SourceAccount" = "456687462806" }
      }
    }]
  })
}

resource "aws_sns_topic_subscription" "phase4" {
  for_each = local.phase4_subscriptions

  topic_arn            = aws_sns_topic.phase4[each.value.topic].arn
  protocol             = "sqs"
  endpoint             = aws_sqs_queue.phase4[each.value.queue].arn
  raw_message_delivery = true
  filter_policy_scope  = "MessageBody"
  filter_policy        = jsonencode(each.value.filter)

  depends_on = [aws_sqs_queue_policy.phase4_sns_delivery]
}

output "phase4_topic_arns" {
  value = { for name, topic in aws_sns_topic.phase4 : name => topic.arn }
}

output "phase4_queue_urls" {
  value = { for name, queue in aws_sqs_queue.phase4 : name => queue.id }
}

output "phase4_queue_arns" {
  value = { for name, queue in aws_sqs_queue.phase4 : name => queue.arn }
}

output "phase4_dlq_urls" {
  value = { for name, queue in aws_sqs_queue.phase4_dlq : name => queue.id }
}
