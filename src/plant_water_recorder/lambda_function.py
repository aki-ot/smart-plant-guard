import os
import json
import boto3
import datetime
from decimal import Decimal

dynamodb = boto3.resource('dynamodb')
table = dynamodb.Table(os.environ['TABLE_NAME'])

GARDEN_ID = os.environ.get('GARDEN_ID', 'home-tokyo')
SATURATED = Decimal('0.40')

def record_handler(event, context):
    if event.get('rawPath') == '/favicon.ico':
            return {
                'statusCode': 200,
                'body': 'No icon here'
            }
    try:
        now_utc = datetime.datetime.now(datetime.timezone.utc)
        timestamp_str = now_utc.isoformat()

        # 水やり実施履歴を新しいレコードとして追加
        table.put_item(Item={
            'garden_id': GARDEN_ID,
            'timestamp': timestamp_str,
            'current_soil_moisture': SATURATED,
            'last_reset_time': timestamp_str,
            'notes': '水やり実施',
            'ttl': int((now_utc + datetime.timedelta(days=90)).timestamp())
        })

        return {
            'statusCode': 200,
            'body': json.dumps({'message': 'Reset OK'})
        }
    except Exception as e:
        print(f"エラー発生: {str(e)}")
        return {
            'statusCode': 500,
            'body': json.dumps({'error': 'Internal Server Error'})
        }
    