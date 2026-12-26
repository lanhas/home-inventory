# 家有 v1 · 第一阶段协议

UTF-8 JSON，字段大小写如下。HTTPS 使用配对时从主机直接取到的自签名证书 SHA-256 指纹（小写十六进制）固定信任。拒绝不同证书，禁止重定向。首次校验后才可发送凭证。GET /v1/health 无凭证返回 {"ok":true}。POST /v1/pair 消费一次性邀请，其他接口全部校验 Authorization: Bearer <token>。数据目录对应一个家庭。密钥不落普通客户端数据库。

POST /v1/pair 请求 {"invite":"...","device_name":"iPhone"}，成功 200 {"family_id":"...","device_id":"...","token":"..."}。邀请为十分钟有效的一次性随机值。

GET /v1/sync/status 成功 200 {"family_id":"...","epoch":"...","latest_seq":0} 。客户端每轮检查家庭及代次。首次配对后首轮获取 epoch。代次改变时保留本地内容和队列，提示人工核对。

PUT /v1/media/{sha256} 上传原始二进制，Content-Type 为 image/jpeg、image/png、image/webp 或 image/heic，{sha256} 小写十六进制，最多 20 MiB。服务器按实际内容、摘要和大小校验、原子落盘。可重复 PUT，成功 200 或 204。GET 同路径返回原始字节。第一版只接收一张封面，iOS 采集后尽量转为 JPEG，便于 Windows 显示。

POST /v1/sync/operations 新增，固定请求体重试。id 和 op_id 为 UUID v4，location 是完整路径文本，tags 为字符串列表，photo_hash 为空字符串时无图。name 必填、location 可选。category 和 subcategory 是中文。purchased_on 是 YYYY-MM-DD 或空字符串。created_at UTC ISO8601 RFC3339。示例
```json
{"family_id":"...","epoch":"...","op_id":"...","base_rev":0,"item":{"id":"...","name":"格纹围巾","category":"衣橱","subcategory":"围巾","location":"主卧 / 衣柜 / 上层","tags":["冬季"],"purchased_on":"2026-12-20","photo_hash":"...","created_at":"2026-12-26T03:00:00.000Z"}}
```
成功 200 {"op_id":"...","seq":1,"revision":1}，同设备同请求同 op_id 重试给相同结果。图片不存在返回 409 media_missing，家庭、代次或 ID 冲突也返回 409。

GET /v1/sync/changes?after=0&limit=100 成功 200 {"family_id":"...","epoch":"...","changes":[{"seq":1,"op_id":"...","revision":1,"item":{...}}],"next_seq":1,"has_more":false}。按 seq 递增，next_seq 为本页末条 seq，无变化时为 after。回执不推进拉取游标。

失败返回 HTTP 非 2xx，JSON {"error":"machine_code"}。错误身份 401，格式错误 400，超大 413，冲突 409。当前协议只做新增，不传库存编辑或删除。
