output "sns_topic_arn" {
  description = "作成されたSNSトピックのARN"
  value       = aws_sns_topic.plant_notification.arn
}