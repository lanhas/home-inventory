"""在内存中验证设计草案，不访问真实家庭数据库。执行 python3 docs/check_schema.py。"""
from pathlib import Path
import sqlite3

sql = Path(__file__).with_name("schema.sql").read_text(encoding="utf-8")
shared, rest = sql.split("-- B. 仅主机。")
host, client = rest.split("-- C. 仅客户端。")
host = host.split("\n", 1)[1]
client = client.split("\n", 1)[1]


def reject(db, query):
    try:
        db.execute(query)
    except sqlite3.IntegrityError:
        return
    raise AssertionError(query)


def check(mode, source):
    db = sqlite3.connect(":memory:")
    db.executescript(source)
    run = db.execute
    run("INSERT INTO categories(id,name,revision,updated_at) VALUES ('c','纸品',1,'2026-01-01T00:00:00Z')")
    run("""INSERT INTO items(id,name,category_id,kind,unit,quantity_milli,revision,created_at,updated_at)
           VALUES ('a','抽纸','c','stock','包',4000,1,'2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')""")
    reject(db, "UPDATE items SET quantity_milli=-1")
    reject(db, "UPDATE items SET kind='single'")
    reject(db, "UPDATE items SET extra_json='not_json'")
    reject(db, "UPDATE items SET category_id='missing'")
    run("INSERT INTO item_images VALUES ('img1','a','abc','image/jpeg',99,'cover',0)")
    reject(db, "INSERT INTO item_images VALUES ('img2','a','def','image/jpeg',77,'cover',1)")
    if mode != "client":
        run("INSERT INTO devices VALUES ('d','iPhone','hash','2026-01-01T00:00:00Z',NULL)")
        receipt = "INSERT INTO op_receipts VALUES ('op','d','payload','{}','2026-01-01T00:00:00Z')"
        run(receipt)
        reject(db, receipt)
        run("INSERT INTO changelog(op_id,entity_type,entity_id,revision,snapshot_json) VALUES ('op','item','a',1,'{}')")
        reject(db, "INSERT INTO changelog(op_id,entity_type,entity_id,revision,snapshot_json) VALUES ('op','item','a',1,'{}')")
        run("INSERT INTO stock_movements VALUES ('op','a','initial',4000,4000,1,'2026-01-01T00:00:00Z')")
        reject(db, "INSERT INTO stock_movements VALUES ('op2','a','consume',1000,5000,2,'2026-01-01T00:01:00Z')")
    if mode != "host":
        for op in ["move", "use"]:
            run("INSERT INTO outbox(op_id,payload_json,created_at) VALUES (?,'{}','2026-01-01T00:00:00Z')", (op,))
        reject(db, "UPDATE outbox SET state='sending' WHERE queue_no=1")
        run("""INSERT INTO outbox_targets VALUES
               (1,'item','a',1,'{"packs":3}'),(1,'item','b',0,'{"packs":1}'),
               (2,'item','b',NULL,'{"packs":0}')""")
        run("UPDATE outbox SET state='sending' WHERE queue_no=1")
        reject(db, "UPDATE outbox SET state='sending' WHERE queue_no=2")
        run("UPDATE outbox_targets SET base_rev=1 WHERE queue_no=2")
        reject(db, "UPDATE outbox SET state='sending' WHERE queue_no=2")
        run("UPDATE outbox SET state='conflict' WHERE queue_no=1")
        rows = run("SELECT entity_id,json_extract(local_json,'$.packs'),needs_review FROM local_overlay ORDER BY entity_id").fetchall()
        assert rows == [('a', 3, 1), ('b', 0, 1)], rows
        run("DELETE FROM outbox WHERE queue_no=1")
        assert run("SELECT entity_id,needs_review FROM local_overlay").fetchall() == [('b', 0)]
        run("UPDATE outbox SET state='sending' WHERE queue_no=2")
    assert run("PRAGMA foreign_key_check").fetchall() == []
    assert run("PRAGMA integrity_check").fetchone() == ("ok",)
    db.close()
    print(mode, "OK")


if __name__ == "__main__":
    print("SQLite", sqlite3.sqlite_version)
    for name, extra in (("host", host), ("client", client), ("combined", host + client)):
        check(name, shared + extra)
