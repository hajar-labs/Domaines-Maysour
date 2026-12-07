# --- Lambda "alerte stock bas" + SES (étape 8) ---

variable "alert_sender" {
  description = "Adresse d'envoi de l'alerte (vérifiée dans SES)"
  type        = string
}

variable "alert_recipient" {
  description = "Adresse qui reçoit l'alerte (vérifiée dans SES tant que le compte est en sandbox)"
  type        = string
}

data "archive_file" "low_stock" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/low_stock"
  output_path = "${path.module}/build/low_stock.zip"
}

resource "aws_iam_role" "low_stock" {
  name = "${var.name_prefix}-low-stock-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "low_stock_logs" {
  role       = aws_iam_role.low_stock.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "low_stock_ses" {
  name = "send-email"
  role = aws_iam_role.low_stock.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ses:SendEmail"]
      Resource = "arn:aws:ses:${var.region}:${data.aws_caller_identity.current.account_id}:identity/*"
    }]
  })
}

resource "aws_cloudwatch_log_group" "low_stock" {
  name              = "/aws/lambda/${var.name_prefix}-low-stock-alert"
  retention_in_days = 14
}

resource "aws_lambda_function" "low_stock" {
  function_name    = "${var.name_prefix}-low-stock-alert"
  role             = aws_iam_role.low_stock.arn
  runtime          = "python3.12"
  handler          = "handler.lambda_handler"
  filename         = data.archive_file.low_stock.output_path
  source_code_hash = data.archive_file.low_stock.output_base64sha256
  timeout          = 15
  memory_size      = 128

  environment {
    variables = {
      ALERT_SENDER    = var.alert_sender
      ALERT_RECIPIENT = var.alert_recipient
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.low_stock,
    aws_iam_role_policy_attachment.low_stock_logs
  ]
}

# --- Droit pour l'instance Odoo d'appeler cette Lambda ---
resource "aws_iam_role_policy" "odoo_invoke_alert" {
  name = "invoke-low-stock-alert"
  role = aws_iam_role.odoo.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = aws_lambda_function.low_stock.arn
    }]
  })
}

output "low_stock_lambda_name" {
  value = aws_lambda_function.low_stock.function_name
}
