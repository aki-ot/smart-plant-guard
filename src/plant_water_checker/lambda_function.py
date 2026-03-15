import os
import json
import boto3
import datetime
import urllib.request
import urllib.parse
import urllib.error
from decimal import Decimal
from boto3.dynamodb.conditions import Key

dynamodb = boto3.resource('dynamodb')
table = dynamodb.Table(os.environ['TABLE_NAME'])
sns = boto3.client('sns')
sns_topic_arn = os.environ['SNS_TOPIC_ARN']
# デフォルトは東京
LAT = os.environ.get('LATITUDE', '35.6895')
LON = os.environ.get('LONGITUDE', '139.6917')
GARDEN_ID = os.environ.get('GARDEN_ID', 'home-tokyo')
SATURATED = Decimal('0.40')
SM_THRESHOLD = Decimal('0.20')
EFFECTIVE_DEPTH_MM = Decimal('100')

def get_openmeteo():
    url = "https://api.open-meteo.com/v1/forecast"
    params = {
        "latitude": LAT,
        "longitude": LON,
        "hourly": "soil_moisture_0_to_1cm,et0_fao_evapotranspiration,precipitation",
        "timezone": "Asia/Tokyo",
        "past_days": 1,
        "forecast_days": 1
    }
    query_string = urllib.parse.urlencode(params)
    try:
        with urllib.request.urlopen(f"{url}?{query_string}") as response:
            return json.loads(response.read().decode('utf-8'))
    except urllib.error.URLError as e:
        raise Exception(f"API通信エラー: {e}")

def lambda_handler(event, context):
    data = get_openmeteo()
    now_utc = datetime.datetime.now(datetime.timezone.utc)
    
    # 最新の履歴を取得
    resp = table.query(
        KeyConditionExpression=Key('garden_id').eq(GARDEN_ID),
        ScanIndexForward=False, # 降順（最新のものを取得）
        Limit=1
    )
    items = resp.get('Items', [])
    if items:
        last_item = items[0]
        current_sm = Decimal(str(last_item.get('current_soil_moisture', SATURATED)))
        # ISO形式の文字列をdatetimeオブジェクトに変換
        last_update = datetime.datetime.fromisoformat(last_item['timestamp'].replace('Z', '+00:00'))
        last_reset = last_item.get('last_reset_time', None)
    else:
        # 初回実行時
        current_sm = SATURATED
        last_update = now_utc - datetime.timedelta(hours=24) # 初回は便宜上24日前
        last_reset = now_utc.isoformat() # 初回実行時を最初のリセット時間（満タン状態）として記録する

    # APIのhourlyデータから、前回更新〜現在の間のインデックスを抽出
    # Open-Meteoの時刻文字列は '2026-03-15T10:00' のような形式
    hourly_times = data['hourly']['time']
    precip_list = data['hourly']['precipitation']
    et0_list = data['hourly']['et0_fao_evapotranspiration']
    
    total_rain = Decimal('0')
    total_et0 = Decimal('0')
    count = 0

    for i, t_str in enumerate(hourly_times):
        # APIの時刻(JST)を比較用に変換
        t_dt = datetime.datetime.strptime(t_str, '%Y-%m-%dT%H:%M').replace(tzinfo=datetime.timezone(datetime.timedelta(hours=9)))
        
        # 前回更新から現在までの間のデータだけを合算
        if last_update < t_dt <= now_utc:
            total_rain += Decimal(str(precip_list[i] or 0))
            total_et0 += Decimal(str(et0_list[i] or 0))
            count += 1


    # 大雨基準 (例: 20mm)
    RESET_THRESHOLD = Decimal('20.0')

    if total_rain > RESET_THRESHOLD:
        # 大雨時：APIの土壌水分値に強制同期（自己修復）
        # data['hourly']['soil_moisture_0_to_1cm'] の最新値を取得
        api_sm_latest = Decimal(str(data['hourly']['soil_moisture_0_to_1cm'][-1]))
        predicted_sm = api_sm_latest
        last_reset = now_utc.isoformat()  # 大雨も自然のリセットとみなす
        notes = f"大雨リセット検知（雨: {total_rain}mm, API値: {api_sm_latest:.3f} に同期）"
    else:
        # 通常時：前回の値に差分を適用
        rain_effect = total_rain / EFFECTIVE_DEPTH_MM
        reduction = total_et0 / EFFECTIVE_DEPTH_MM
        predicted_sm = max(Decimal('0'), min(SATURATED, current_sm + rain_effect - reduction))
        notes = f"{count}時間分の差分計算（雨: +{rain_effect:.3f}, 蒸散: -{reduction:.3f}）"

    # 保存
    table.put_item(Item={
        'garden_id': GARDEN_ID,
        'timestamp': now_utc.isoformat(),
        'current_soil_moisture': predicted_sm,
        'last_reset_time': last_reset,
        'notes': notes,
        'ttl': int((now_utc + datetime.timedelta(days=90)).timestamp())
    })

    # 通知メッセージ作成
    if predicted_sm > SM_THRESHOLD:
        remaining = predicted_sm - SM_THRESHOLD
        hourly_reduction = reduction / Decimal('24') if reduction > 0 else Decimal('0.0001')
        hours_left = remaining / hourly_reduction
        days_left = int(hours_left // 24)
        hours_left_day = int(hours_left % 24)
        msg = f"現在の推定含水率: {predicted_sm:.3f}\nあと約{days_left}日{hours_left_day}時間で{SM_THRESHOLD}を下回る見込みです"
    else:
        msg = f"【水やり推奨】{SM_THRESHOLD}以下です。\n予測含水率: {predicted_sm:.3f}"

    msg += f"\n\n記録URL: {os.environ.get('RECORDER_URL', 'URL未設定')}"
    
    # SNS通知用にJST時刻を生成
    today_str = datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=9))).strftime('%Y/%m/%d')
    sns.publish(TopicArn=sns_topic_arn, Message=msg, Subject=f"【{today_str}】水やりアラート")

    return {'status': 'ok', 'predicted': float(predicted_sm)}
