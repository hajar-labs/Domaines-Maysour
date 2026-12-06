# --- Files SQS : commandes + DLQ (étapes 3 et 4) ---

resource "aws_sqs_queue" "orders_dlq" {
  name                      = "${var.name_prefix}-orders-dlq"
  message_retention_seconds = 1209600 # 14 jours
}

resource "aws_sqs_queue" "orders" {
  name = "${var.name_prefix}-orders"

  # Au moins 6 x le timeout de la Lambda (30 s)
  visibility_timeout_seconds = 180
  message_retention_seconds  = 345600 # 4 jours

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.orders_dlq.arn
    maxReceiveCount     = 3
  })
}

# --- Utilisateur IAM pour la boutique Azure : envoi uniquement ---
resource "aws_iam_user" "shop_sender" {
  name = "${var.name_prefix}-shop-sender"
}

resource "aws_iam_user_policy" "shop_sender" {
  name = "send-to-orders-queue"
  user = aws_iam_user.shop_sender.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["sqs:SendMessage"]
      Resource = aws_sqs_queue.orders.arn
    }]
  })
}

output "orders_queue_url" {
  value = aws_sqs_queue.orders.url
}

output "orders_dlq_url" {
  value = aws_sqs_queue.orders_dlq.url
}
