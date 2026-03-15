# ----------------------------------------------------------------
# プロバイダー設定
# ----------------------------------------------------------------
provider "aws" {
  region = var.aws_region
}

# ----------------------------------------------------------------
# Lambdaコードの自動ZIP化
# ----------------------------------------------------------------

data "archive_file" "checke_lambda_zip" {
  type        = "zip"
  source_file = "${path.module}/../src/plant_water_checker/lambda_function.py"
  output_path = "${path.module}/checke_lambda_function_payload.zip"
}

data "archive_file" "recorder_lambda_zip" {
  type        = "zip"
  source_file = "${path.module}/../src/plant_water_recorder/lambda_function.py"
  output_path = "${path.module}/recorder_lambda_function_payload.zip"
}

# ----------------------------------------------------------------
# SNS（通知先）
# ----------------------------------------------------------------
resource "aws_sns_topic" "plant_notification" {
  name = "plant-watering-topic"
  display_name = "PlantCare"
}

resource "aws_sns_topic_subscription" "email_target" {
  topic_arn = aws_sns_topic.plant_notification.arn
  protocol  = "email"
  endpoint  = var.notification_email # 変数から読み込み
}

# ----------------------------------------------------------------
# データ取得用Lambda関数
# ----------------------------------------------------------------
resource "aws_lambda_function" "water_checker" {
  filename         = data.archive_file.checke_lambda_zip.output_path
  function_name    = "plant_water_checker"
  role             = aws_iam_role.lambda_role.arn
  handler          = "lambda_function.lambda_handler"
  runtime          = "python3.12"
  timeout          = 10

  environment {
    variables = {
      SNS_TOPIC_ARN   = aws_sns_topic.plant_notification.arn
      TABLE_NAME = aws_dynamodb_table.garden_soil_status.name
      LATITUDE = var.latitude # 変数から読み込み
      LONGITUDE = var.longitude # 変数から読み込み
      RECORDER_URL  = aws_lambda_function_url.recorder_url.function_url
    }
  }

# ----------------------------------------------------------------
# データ取得用Lambdaログ
# ----------------------------------------------------------------
resource "aws_cloudwatch_log_group" "checker_lambda_log" {
  name              = "/aws/lambda/${aws_lambda_function.water_checker.function_name}"
  retention_in_days = 7 # 7日間だけ保存（コスト節約）
}

# ----------------------------------------------------------------
# 記録用Lambda関数
# ----------------------------------------------------------------
resource "aws_lambda_function" "water_recorder" {
  filename      = data.archive_file.recorder_lambda_zip.output_path
  function_name = "plant_water_recorder"
  role          = aws_iam_role.lambda_role.arn
  handler       = "lambda_function.record_handler"
  runtime       = "python3.12"
  timeout       = 10

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.garden_soil_status.name
    }
  }
}

# ----------------------------------------------------------------
# 記録用Lambdaログ
# ----------------------------------------------------------------
resource "aws_cloudwatch_log_group" "recorder_lambda_log" {
  name              = "/aws/lambda/${aws_lambda_function.water_recorder.function_name}"
  retention_in_days = 7 # 7日間だけ保存（コスト節約）
}

# ----------------------------------------------------------------
# EventBridge（1日1回起動のスケジュール）
# ----------------------------------------------------------------
resource "aws_cloudwatch_event_rule" "daily_check" {
  name                = "daily-plant-check-rule"
  description         = "Run once a day"
  schedule_expression = "cron(0 0 * * ? *)" # 毎日UTC 0:00 (日本時間 9:00)
}

resource "aws_cloudwatch_event_target" "check_lambda" {
  rule      = aws_cloudwatch_event_rule.daily_check.name
  target_id = "TriggerLambda"
  arn       = aws_lambda_function.water_checker.arn
}

# Lambdaを呼ぶ許可をEventBridgeに与える
resource "aws_lambda_permission" "allow_eventbridge" {
  statement_id  = "AllowExecutionFromEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.water_checker.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.daily_check.arn
}

# ----------------------------------------------------------------
# IAMロール（権限設定）
# ----------------------------------------------------------------
resource "aws_iam_role" "lambda_role" {
  name = "plant_checker_lambda_role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

# ----------------------------------------------------------------
# SNS送信権限の付与
# ----------------------------------------------------------------
resource "aws_iam_role_policy" "lambda_sns_policy" {
  name = "lambda_sns_policy"
  role = aws_iam_role.lambda_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action   = "sns:Publish"
        Effect   = "Allow"
        Resource = aws_sns_topic.plant_notification.arn
      },
      {
        Action   = "logs:CreateLogGroup"
        Effect   = "Allow"
        Resource = "arn:aws:logs:*:*:*"
      },
      {
        Action   = "logs:CreateLogStream"
        Effect   = "Allow"
        Resource = "arn:aws:logs:*:*:*"
      },
      {
        Action   = "logs:PutLogEvents"
        Effect   = "Allow"
        Resource = "arn:aws:logs:*:*:*"
      }
    ]
  })
}

# ----------------------------------------------------------------
# DynamoDB操作権限を追加
# ----------------------------------------------------------------
resource "aws_iam_role_policy" "lambda_dynamo_policy" {
  name = "lambda_dynamo_policy"
  role = aws_iam_role.lambda_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action   = [
          "dynamodb:GetItem",
          "dynamodb:PutItem",
           "dynamodb:UpdateItem",
           "dynamodb:Query",
           "dynamodb:Scan",
           "dynamodb:DeleteItem"
           ]
        Effect   = "Allow"
        Resource = [
          "${aws_dynamodb_table.garden_soil_status.arn}"
        ]
      }
    ]
  })
}

# ----------------------------------------------------------------
# DynamoDBテーブル: SoilStateDaily (毎日状態保存用)
# ----------------------------------------------------------------
resource "aws_dynamodb_table" "garden_soil_status" {
  name         = "GardenSoilStatus"
  billing_mode = "PAY_PER_REQUEST"
  
  # パーティションキー
  hash_key     = "garden_id"
  # ソートキー
  range_key    = "timestamp"

  attribute {
    name = "garden_id"
    type = "S"
  }

  attribute {
    name = "timestamp"
    type = "S"
  }

  ttl {
    attribute_name = "ttl"
    enabled        = true
  }
}

# ----------------------------------------------------------------
# 記録用LambdのURL
# ----------------------------------------------------------------
resource "aws_lambda_function_url" "recorder_url" {
  function_name      = aws_lambda_function.water_recorder.function_name
  authorization_type = "NONE" 

  cors {
    allow_origins = ["*"]
  }
}

# 発行されたURLをターミナルに表示する
output "water_recorder_url" {
  value = aws_lambda_function_url.recorder_url.function_url
}
