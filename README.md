# Smart Plant Guard

**気象APIだけで土の乾燥を予測 → 「あと何日で水やりが必要か」通知してくれるセンサー不要システム**

![水やりアラート通知例](docs/notification-example.png)
*実際の通知メール（朝9時自動送信）。「あと5日8時間で0.20以下」まで具体的に教えてくれます。*

### 📂 Project Structure
プロジェクトは以下のディレクトリ構成を想定しています。
```bash
.
├── src
│   ├── plant_water_checker
│   │   └── lambda_function.py  # 土壌水分推定・通知用
│   └── plant_water_recorder
│       └── lambda_function.py  # 水やり記録（リセット）用
├── terraform
│   ├── main.tf
│   ├── outputs.tf
│   └── terraform.tfvars        # 設定値（各自作成）
└── README.md
```

## 💡 開発の背景と解決したい課題
**・冬場の水やり管理の難しさ**:蒸散が少なく土が乾きにくい冬場は、感覚的な水やりが根腐れや水切れの原因になりがちです。  
**・行動変容の促進**: 「残業等で帰宅が遅い日でも、具体的な数値と予測日数で通知が来れば重い腰が上がる」という実体験に基づき、動機付けをシステム化しました。  
**・メンテナンスフリーの両立**: 物理センサーは腐食や電池交換の手間がありますが、ソフトウェアによる「デジタルツイン」構成にすることで、設置・維持コストをゼロにしました。　　

## 🛠 技術スタック
**・Infrastructure**: AWS (Lambda, DynamoDB, SNS, EventBridge)  
**・IaC**: Terraform  
**・Language**: Python 3.12  
**・API**: Open-Meteo API (Agriculture & Forecast)  

![Python](https://img.shields.io/badge/Python-3.12-blue)
![AWS](https://img.shields.io/badge/AWS-Lambda%20%7C%20DynamoDB-orange)
![Terraform](https://img.shields.io/badge/Terraform-1.x-purple)

```mermaid
graph TD
    OM[Open-Meteo API<br/>気象データ取得] 
    --> L1[Lambda: 土壌水分推定<br/>毎日朝9時実行]

    L1 <--> DB[(DynamoDB<br/>Soil Status<br/>最新状態のみ保存)]

    L1 --> SNS[SNS<br/>通知送信]
    SNS --> Email[メール通知<br/>「現在の含水率: 0.xxx」<br/>「あと約x日xx時間」<br/>記録URL付き]

    Email -->|"URLクリック<br/>1タップ"| L2[Lambda: 水やりリセット<br/>Function URL]

    L2 --> DB

    style OM fill:#e3f2fd,stroke:#1976d2
    style L1 fill:#fff3e0,stroke:#f57c00,stroke-width:3px
    style L2 fill:#fff3e0,stroke:#f57c00,stroke-width:3px
    style DB fill:#e8f5e9,stroke:#388e3c,stroke-width:3px
    style SNS fill:#f3e5f5,stroke:#7b1fa2
    style Email fill:#fce4ec,stroke:#c2185b,stroke-width:2px
```

## 🌟 技術的なこだわり
### 1. ハイブリッド・キャリブレーション・ロジック  
 単なるシミュレーションでは時間の経過とともに現実との乖離（ドリフト）が発生します。本システムでは以下の2段階計算により、自己修復的な推定を実現しています。  
- **通常推移**: 参照蒸発散量 ($ET_0$) と降水量に基づき、10号鉢相当の有効土層深 ($100mm$) から水分増減を算出。  
- **大雨リセット ($>20mm$)**: 気象APIの土壌水分実測値に強制同期させることで、累積計算誤差を自動補正。
- **簡潔・安全側の設計**:多様な植物を育てる環境において、個別の係数を設定する複雑さを避け、最も乾燥に弱い植物を基準とする『安全側の設計（Fail-safe Design）』を採用。実用的なメンテナンス性の向上を図った。

### 2. 実用性を重視したUX設計
- **動的な通知件名** スマホの通知画面で即座に状況を判断できるよう、件名に 【要水やり】 等のステータスと日付を自動付与。  
- **予測機能**: 「あと何日・何時間で閾値を下回るか」を算出。ユーザーが「今夜やるべきか、明日でも良いか」を判断できる情報を提供します。
- **ワンタップ・フィードバック**: Lambda Function URL を活用。 メール内のURLをタップするだけで、物理的な水やりアクションをシステムに即座に反映します。  
  
 ### 3. 運用・保守性を重視した実装
- **標準ライブラリへの回帰**: 依存関係を減らしLambdaの起動速度を最適化するため、標準ライブラリ `urllib.request` を採用。
- **冪等性と柔軟性の確保**: 「前回実行時からの差分」を計算するロジックにより、二重実行や実行タイミングのズレに強い設計。
- **IaC による一貫性**: Terraform により、IAMポリシー（最小権限の原則）からDynamoDBのTTL設定まで一括管理。
- **AWS無料枠のフル活用**: 全コンポーネントを無料枠内で運用可能。  

## 🚀使い方
### Prerequisites
- AWS CLI 配置済み / 認証完了
- Terraform v1.x 以上
- 送信先メールアドレス（SNSサブスクリプション確認用）

### Configuration
デプロイ前に terraform/terraform.tfvars を作成し、以下の変数を定義してください。

    # 通知先のメールアドレス
    notification_email = "your-email@example.com"

    # 設置場所の緯度・経度（例：東京）
    latitude           = "35.6895"
    longitude          = "139.6917"

### Setup & Deployment
1. **Repository Clone**:
   ```bash
   git clone [Your Repository URL]
   cd smart-plant-guard
2. **terraform init**:
    ```
    terraform init
3. **Deploy**:
    ```
    # 環境変数（緯度・経度・SNS通知先等）を確認しデプロイ
    terraform apply
4. **SNS Confirmation**:
    指定したメールアドレスに届く ***AWS Notification - Subscription*** Confirmation メールの Confirm subscription をクリックしてください。  

  


# 今後の強化予定
- **セキュリティの強化**: Lambda Function URLのAuthTypeをIAM署名必須に変更してセキュリティをさらに向上。  
- **マルチデバイス・マルチプラント対応**: 現在の ***garden_id***（パーティションキー）を活用し、複数の鉢植えを個別に管理・通知できる機能の拡張。
- **AI によるパーソナライズ**: 生成AI（Amazon Bedrock等）と連携し、植物の種類に応じた最適な作物係数の動的適用や、お手入れアドバイスの自動生成。


## 📄 License
MIT License - 自由に使って・改変してください！