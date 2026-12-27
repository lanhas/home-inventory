# 家有 v1 · 物品同步协议

UTF-8 JSON，字段大小写如下。HTTPS 使用配对时从主机直接取到的自签名证书 SHA-256 指纹（小写十六进制）固定信任。拒绝不同证书，禁止重定向。首次校验后才可发送凭证。GET /v1/health 无凭证返回 {"ok":true}。POST /v1/pair 消费一次性邀请，其他接口全部校验 Authorization: Bearer <token>。数据目录对应一个家庭。密钥不落普通客户端数据库。

POST /v1/pair 请求 {"invite":"...","device_name":"iPhone"}，成功 200 {"family_id":"...","device_id":"...","token":"..."}。邀请为十分钟有效的一次性随机值。

## 能力协商与升级

支持编辑的客户端在每次请求中发送 `X-Jiayou-Sync: 2`，继续使用原有 `/v1` 路径。GET /v1/sync/status 成功 200 返回

```json
{"family_id":"...","epoch":"...","latest_seq":0,"supports_edits":true}
```

客户端每轮检查家庭及代次。首次配对后首轮获取 epoch。代次改变时保留本地内容和队列，提示人工核对。若旧主机未返回 `supports_edits: true`，客户端应保留待传编辑，等待主机升级。新增仍使用原协议。

升级主机沿用 v1 库、家庭标识、代次、配对、变更历史和回执，无需重建。建议在首次编辑前升级家中所有客户端。主机按家庭判断兼容性。

- 首次编辑提交前，未声明上述能力的客户端仍可新增、重试和拉取。其 `base_rev > 0` 请求沿用原来的 409 `revision_conflict`。
- 首次编辑提交后，已认证但未携带该请求头或值不为 `2` 的客户端访问 status、changes、operations 均返回 426 `client_upgrade_required`，包括旧操作的重试。升级客户端后可用原配对、游标和队列继续同步。健康检查、配对和照片接口不受此限制。
- 失败或回滚的编辑不会触发升级要求。重启主机不会解除要求。首次编辑后请勿回退到仅支持新增的主机程序。

## 照片

PUT /v1/media/{sha256} 上传原始二进制，Content-Type 为 image/jpeg、image/png、image/webp 或 image/heic，{sha256} 小写十六进制，最多 20 MiB。服务器按实际内容、摘要和大小校验、原子落盘。可重复 PUT，成功 200 或 204。GET 同路径返回原始字节。每件物品只接收一张封面，iOS 采集后尽量转为 JPEG，便于 Windows 显示。

## 新增与编辑

POST /v1/sync/operations 每次操作分配新的 op_id，重试时使用同一设备、同一 op_id 和固定请求体。id 和 op_id 为 UUID v4。name、category 和 subcategory 必填，分类和子类使用中文。location 是完整路径文本，tags 为字符串列表。purchased_on 是 YYYY-MM-DD，created_at 是 UTC RFC3339 字符串。

新增使用 `base_rev: 0`，首次入库的 revision 为 1。

```json
{"family_id":"...","epoch":"...","op_id":"11111111-1111-4111-8111-111111111111","base_rev":0,"item":{"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","name":"格纹围巾","category":"衣橱","subcategory":"围巾","location":"主卧 / 衣柜 / 上层","tags":["冬季"],"purchased_on":"2026-12-20","photo_hash":"","created_at":"2026-12-26T03:00:00.000Z"}}
```

编辑使用当前物品的正整数 revision 作为 base_rev，提交完整 item。id 和 created_at 必须保留原字符串。清空位置、购买日期或封面时相应字段传空字符串，清空标签传空数组。新增仍先上传照片。编辑时可以先提交引用现有哈希的操作，避免改位置也重传原图。如果收到 409 `media_missing`，先上传图片，再以同一个操作标识和内容重试。历史快照引用的旧图仍可下载。

```json
{"family_id":"...","epoch":"...","op_id":"22222222-2222-4222-8222-222222222222","base_rev":1,"item":{"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","name":"格纹围巾","category":"衣橱","subcategory":"围巾","location":"玄关 / 抽屉","tags":["冬季"],"purchased_on":"2026-12-20","photo_hash":"","created_at":"2026-12-26T03:00:00.000Z"}}
```

主机在同一事务中更新当前物品、追加完整快照并记录回执。成功 200 返回回执，例如 `{"op_id":"22222222-2222-4222-8222-222222222222","seq":7,"revision":2}`。seq 为全家庭变更序号，revision 为单件物品的版本号，每次成功写入递增 1。相同请求重发时优先返回原回执，即使其他设备已经继续编辑。

## 拉取与冲突

GET /v1/sync/changes?after=0&limit=100 成功 200 返回 `{"family_id":"...","epoch":"...","changes":[{"seq":1,"op_id":"...","revision":1,"item":{...}}],"next_seq":1,"has_more":false}`。按 seq 递增，每条包含提交时的完整物品。相同 id 可在同页或跨页多次出现。next_seq 为本页末条 seq，无变化时为 after。回执不推进拉取游标。

失败返回 HTTP 非 2xx 和 JSON `{"error":"machine_code"}`。错误身份 401，格式错误 400，超大 413。以下冲突返回 409，不会写入变更或回执。

| 错误码 | 情况 |
| --- | --- |
| family_mismatch / epoch_mismatch | 家庭或代次不一致 |
| op_conflict | 其他设备复用 op_id，或同一 op_id 的请求内容变更 |
| item_conflict | 新增时物品 id 已存在 |
| revision_conflict | 编辑目标不存在、版本不符或更改了不可变字段。保留本机改动并拉取主机版本，核对后再用新 op_id 提交 |
| media_missing | 引用的图片未就绪，可补传后重试原操作 |

当前协议不支持删除物品。
