# --- Lambda "commande Odoo" (étapes 4 et 5) ---

variable "odoo_db" {
  description = "Nom exact de la base Odoo"
  type        = string
  default     = "Domaines-Maysour"
}

variable "odoo_login" {
  description = "Login de l'utilisateur API Odoo"
  type        = string
  default     = "api-lambda@maysour.local"
}

variable "customer_name" {
  description = "Nom du client créé dans Odoo pour les commandes de la boutique"
  type        = string
  default     = "La Grande Table Marocaine"
}

variable "odoo_api_key_param" {
  description = "Nom du paramètre SSM qui contient la clé API (créé à la main)"
  type        = string
  default     = "/domaines-maysour/odoo/api_key"
}

data "aws_caller_identity" "current" {}

data "archive_file" "create_order" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/create_order"
  output_path = "${path.module}/build/create_order.zip"
}

resource "aws_iam_role" "create_order" {
  name = "${var.name_prefix}-create-order-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "create_order_logs" {
  role       = aws_iam_role.create_order.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "create_order" {
  name = "sqs-and-ssm"
  role = aws_iam_role.create_order.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "sqs:ReceiveMessage",
          "sqs:DeleteMessage",
          "sqs:GetQueueAttributes"
        ]
        Resource = aws_sqs_queue.orders.arn
      },
      {
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${var.odoo_api_key_param}"
      }
    ]
  })
}

resource "aws_cloudwatch_log_group" "create_order" {
  name              = "/aws/lambda/${var.name_prefix}-create-order"
  retention_in_days = 14
}

resource "aws_lambda_function" "create_order" {
  function_name    = "${var.name_prefix}-create-order"
  role             = aws_iam_role.create_order.arn
  runtime          = "python3.12"
  handler          = "handler.lambda_handler"
  filename         = data.archive_file.create_order.output_path
  source_code_hash = data.archive_file.create_order.output_base64sha256
  timeout          = 30
  memory_size      = 256

  environment {
    variables = {
      ODOO_URL      = "https://${aws_eip.odoo.public_ip}"
      ODOO_DB       = var.odoo_db
      ODOO_LOGIN    = var.odoo_login
      API_KEY_PARAM = var.odoo_api_key_param
      CUSTOMER_NAME = var.customer_name
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.create_order,
    aws_iam_role_policy_attachment.create_order_logs
  ]
}

resource "aws_lambda_event_source_mapping" "orders" {
  event_source_arn = aws_sqs_queue.orders.arn
  function_name    = aws_lambda_function.create_order.arn
  batch_size       = 1
}
