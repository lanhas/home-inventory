-- 家庭物品库 · SQLite 设计草案。每个家庭单独建库，各设备拥有独立副本。
-- 主机执行 A + B，客户端执行 A + C。完整执行只用于评审和内存测试。
-- 使用支持 STRICT 和 JSON 函数的 SQLite。每个连接都应启用外键。
-- 实体 ID 和操作 ID 由发起端生成 UUID 文本。日期 YYYY-MM-DD，时间统一为 UTC ISO 8601。
-- 业务层校验日期、层级无环、引用对象未删除。revision 从 1 起，删除也递增并保留墓碑。
PRAGMA foreign_keys = ON;

-- A. 共享业务表。主机持有权威记录，客户端持有最后已确认的副本。
CREATE TABLE members (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    revision INTEGER NOT NULL CHECK (revision >= 1),
    updated_at TEXT NOT NULL,
    deleted_at TEXT
) STRICT;

CREATE TABLE categories (
    id TEXT PRIMARY KEY,
    parent_id TEXT REFERENCES categories(id) CHECK (parent_id <> id),
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    template TEXT NOT NULL DEFAULT 'general',  -- 决定新增表单及扩展字段的校验规则
    sort_order INTEGER NOT NULL DEFAULT 0,
    revision INTEGER NOT NULL CHECK (revision >= 1),
    updated_at TEXT NOT NULL,
    deleted_at TEXT
) STRICT;
CREATE INDEX categories_tree ON categories(parent_id, sort_order);

CREATE TABLE locations (
    id TEXT PRIMARY KEY,
    parent_id TEXT REFERENCES locations(id) CHECK (parent_id <> id),
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    revision INTEGER NOT NULL CHECK (revision >= 1),
    updated_at TEXT NOT NULL,
    deleted_at TEXT
) STRICT;
CREATE INDEX locations_tree ON locations(parent_id);

CREATE TABLE tags (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    revision INTEGER NOT NULL CHECK (revision >= 1),
    updated_at TEXT NOT NULL,
    deleted_at TEXT
) STRICT;
CREATE UNIQUE INDEX tags_active_name ON tags(name) WHERE deleted_at IS NULL;

-- 一行表示一件实物、一处库存或一处的一个批次。同品跨位置、跨购买批次分行记录。
CREATE TABLE items (
    id TEXT PRIMARY KEY,
    product_id TEXT,                           -- 可选的同品分组 UUID，不依赖某件实物存续
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    category_id TEXT NOT NULL REFERENCES categories(id),
    location_id TEXT REFERENCES locations(id), -- 空值表示尚未登记位置
    member_id TEXT REFERENCES members(id),     -- 空值表示家庭共用
    kind TEXT NOT NULL CHECK (kind IN ('single','stock','batch')),
    unit TEXT NOT NULL CHECK (length(trim(unit)) > 0),
    quantity_milli INTEGER NOT NULL CHECK (quantity_milli >= 0),
    purchased_on TEXT,
    opened_on TEXT,
    expires_on TEXT,
    notes TEXT NOT NULL DEFAULT '',
    extra_json TEXT NOT NULL DEFAULT '{}'      -- 衣物颜色和尺码、电器型号、植物浇水周期等
        CHECK (json_valid(extra_json) AND json_type(extra_json) = 'object'),
    revision INTEGER NOT NULL CHECK (revision >= 1),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    deleted_at TEXT,
    CHECK (kind <> 'single' OR quantity_milli = 1000)
) STRICT;
CREATE INDEX items_category ON items(category_id, created_at DESC) WHERE deleted_at IS NULL;
CREATE INDEX items_location ON items(location_id) WHERE deleted_at IS NULL;
CREATE INDEX items_product ON items(product_id, unit) WHERE deleted_at IS NULL;
CREATE INDEX items_expiring ON items(expires_on) WHERE deleted_at IS NULL AND quantity_milli > 0;

-- 标签关联和图片随物品整体修订。仅替换关联，不删除标签或其他物品引用的文件。
CREATE TABLE item_tags (
    item_id TEXT NOT NULL REFERENCES items(id),
    tag_id TEXT NOT NULL REFERENCES tags(id),
    PRIMARY KEY (item_id, tag_id)
) STRICT;
CREATE INDEX item_tags_reverse ON item_tags(tag_id, item_id);

-- 原图和缩略图存文件，按内容摘要定位。各端绝对路径不进入同步数据。
CREATE TABLE item_images (
    id TEXT PRIMARY KEY,
    item_id TEXT NOT NULL REFERENCES items(id),
    blob_hash TEXT NOT NULL,
    mime_type TEXT NOT NULL,
    byte_size INTEGER NOT NULL CHECK (byte_size > 0),
    purpose TEXT NOT NULL CHECK (purpose IN ('cover','photo','order')),
    sort_order INTEGER NOT NULL DEFAULT 0
) STRICT;
CREATE UNIQUE INDEX item_one_cover ON item_images(item_id) WHERE purpose = 'cover';
CREATE INDEX item_gallery ON item_images(item_id, sort_order);

-- 按物品记录初始入库、补货、消耗和盘点。1000 表示 1 个单位，250 表示 0.25 个单位。
-- 数量变化与物品 revision 在同一事务内提交。流水只追加，纠错另记调整，已有流水不能改单位。
CREATE TABLE stock_movements (
    op_id TEXT NOT NULL,
    item_id TEXT NOT NULL REFERENCES items(id),
    reason TEXT NOT NULL CHECK (reason IN ('initial','restock','consume','adjust')),
    delta_milli INTEGER NOT NULL CHECK (delta_milli <> 0),
    balance_milli INTEGER NOT NULL CHECK (balance_milli >= 0),
    revision INTEGER NOT NULL CHECK (revision >= 1),
    occurred_at TEXT NOT NULL,
    PRIMARY KEY (op_id, item_id),
    UNIQUE (item_id, revision),
    CHECK (reason = 'adjust'
        OR (reason = 'consume' AND delta_milli < 0)
        OR (reason IN ('initial','restock') AND delta_milli > 0))
) STRICT;

-- 搭配保存衣物 ID 和展示顺序。衣物被移除后，旧搭配保留占位提示。
CREATE TABLE outfits (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    member_id TEXT REFERENCES members(id),
    notes TEXT NOT NULL DEFAULT '',
    revision INTEGER NOT NULL CHECK (revision >= 1),
    updated_at TEXT NOT NULL,
    deleted_at TEXT
) STRICT;
CREATE TABLE outfit_items (
    outfit_id TEXT NOT NULL REFERENCES outfits(id),
    item_id TEXT NOT NULL REFERENCES items(id),
    sort_order INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (outfit_id, item_id)
) STRICT;
CREATE INDEX outfit_lookup ON outfit_items(item_id);

-- B. 仅主机。恢复旧备份后生成新的 epoch，防止旧游标和操作静默跨越恢复点。
CREATE TABLE server_state (
    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
    family_id TEXT NOT NULL,
    epoch TEXT NOT NULL,
    min_cursor INTEGER NOT NULL DEFAULT 0 CHECK (min_cursor >= 0)
) STRICT;
CREATE TABLE devices (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    credential_hash TEXT NOT NULL UNIQUE,
    paired_at TEXT NOT NULL,
    revoked_at TEXT
) STRICT;

-- 先核对家庭、epoch 和设备，再查 op_id。重试须与原设备及请求摘要一致。
-- base_rev = 0 代表创建，更新或删除需等于当前 revision。冲突时返回当前快照供用户选择。
-- 成功操作在同一事务提交业务变更、日志和回执，回执可用于响应丢失后的重试。
CREATE TABLE op_receipts (
    op_id TEXT PRIMARY KEY,
    device_id TEXT NOT NULL REFERENCES devices(id),
    request_hash TEXT NOT NULL,
    response_json TEXT NOT NULL CHECK (json_valid(response_json)),
    committed_at TEXT NOT NULL
) STRICT;
CREATE TABLE changelog (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    op_id TEXT NOT NULL REFERENCES op_receipts(op_id),
    entity_type TEXT NOT NULL,
    entity_id TEXT NOT NULL,
    revision INTEGER NOT NULL CHECK (revision >= 1),
    snapshot_json TEXT NOT NULL CHECK (json_valid(snapshot_json)), -- 含关联、当次流水或删除标记
    UNIQUE (entity_type, entity_id, revision)
) STRICT;

-- C. 仅客户端。首次配对后初始化。回拉以 seq 排序，按页事务更新 A 和 last_seq。
-- 推送回执不能单独推进拉取游标。epoch 改变或游标过旧时保留本地队列，再核对新快照。
CREATE TABLE sync_state (
    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
    family_id TEXT NOT NULL,
    device_id TEXT NOT NULL,
    epoch TEXT NOT NULL,
    last_seq INTEGER NOT NULL DEFAULT 0 CHECK (last_seq >= 0),
    last_synced_at TEXT
) STRICT;

-- 先持久化原图，再写入本地操作及完整预览。关联的新分类、标签、衣物等需先获主机确认。
-- 同一实体顺序提交。后续编辑可先将 base_rev 留空，待前一笔确认后填入，发出后冻结请求。
-- 收到成功回执后，用同一事务按版本更新 A 并删除对应队列行。进程重启后原样重试发送中的请求。
CREATE TABLE outbox (
    queue_no INTEGER PRIMARY KEY AUTOINCREMENT,
    op_id TEXT NOT NULL UNIQUE,
    payload_json TEXT NOT NULL CHECK (json_valid(payload_json)),
    state TEXT NOT NULL DEFAULT 'pending'
        CHECK (state IN ('pending','sending','retry','conflict','failed')),
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    retry_at TEXT,
    last_error TEXT,
    created_at TEXT NOT NULL
) STRICT;

-- 操作与目标同一事务入队。移库等操作包含多条本地快照、共享一次确认和一次回滚。
CREATE TABLE outbox_targets (
    queue_no INTEGER NOT NULL REFERENCES outbox(queue_no) ON DELETE CASCADE,
    entity_type TEXT NOT NULL,
    entity_id TEXT NOT NULL,
    base_rev INTEGER CHECK (base_rev >= 0),
    local_json TEXT NOT NULL CHECK (json_valid(local_json)),
    PRIMARY KEY (queue_no, entity_type, entity_id)
) STRICT;
CREATE INDEX outbox_entity ON outbox_targets(entity_type, entity_id, queue_no);

-- 同一操作的全部目标都到达队首并绑定基准版本后，才允许发送。
CREATE TRIGGER outbox_start_pending BEFORE INSERT ON outbox
WHEN NEW.state <> 'pending'
BEGIN
    SELECT RAISE(ABORT, 'new operations must start pending');
END;
CREATE TRIGGER outbox_validate_send BEFORE UPDATE OF state ON outbox
WHEN NEW.state = 'sending'
BEGIN
    SELECT RAISE(ABORT, 'missing targets or revisions')
    WHERE NOT EXISTS (SELECT 1 FROM outbox_targets WHERE queue_no = NEW.queue_no)
       OR EXISTS (SELECT 1 FROM outbox_targets WHERE queue_no = NEW.queue_no AND base_rev IS NULL);
    SELECT RAISE(ABORT, 'prior operation unresolved')
    WHERE EXISTS (
        SELECT 1 FROM outbox_targets AS t JOIN outbox_targets AS p USING(entity_type, entity_id)
        WHERE t.queue_no = NEW.queue_no AND p.queue_no < t.queue_no
    );
END;

-- 列表、搜索和问答将最新本地快照覆盖到已确认副本上，包含离线新建和待删除实体。
-- 任一早期操作发生冲突或失败时，后续编辑仍可预览，界面保留待处理提示。
CREATE VIEW local_overlay AS
SELECT t.entity_type, t.entity_id, t.local_json, q.needs_review
FROM outbox_targets AS t
JOIN (
    SELECT entity_type, entity_id, MAX(queue_no) AS latest,
           MAX(state IN ('conflict','failed')) AS needs_review
    FROM outbox_targets JOIN outbox USING (queue_no)
    GROUP BY entity_type, entity_id
) AS q ON t.queue_no = q.latest AND t.entity_type = q.entity_type AND t.entity_id = q.entity_id;
