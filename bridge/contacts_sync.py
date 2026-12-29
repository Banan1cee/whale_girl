"""联系人清单同步（桥接侧）。

wxid 只有微信自己的库里读得到，所以由桥接把「联系人 + 群」的精简清单推给服务端，
启动器再用它做白名单 / 黑名单的选择器。

这里只做两件事：从 DB 取数（容错）、按协议整理成 [{wxid,name,remark,isGroup}]。
推送由 engine 调用服务端的 /api/wechat/contacts/sync 完成。
"""

MAX_CONTACTS = 5000


def _clean(value, limit=120):
    text = str(value if value is not None else "").replace("\x00", " ").strip()
    return text[:limit]


def normalize_item(username, name="", remark="", is_group=False, wechat_id=""):
    wxid = _clean(username, 120)
    if not wxid:
        return None
    group = bool(is_group) or wxid.endswith("@chatroom")
    nickname = _clean(name, 80) or wxid
    note = _clean(remark, 80)
    item = {"wxid": wxid, "name": nickname, "remark": note, "isGroup": group}
    alias = _clean(wechat_id)
    if not group and alias:
        item["wechatId"] = alias
    item["relationship"] = "group" if group else ("service" if wxid == "filehelper" else "unknown")
    return item


def _fallback_log(*args):
    """没人注入 log 时兜底打印：行解析异常绝不能静默吞掉（L8）。"""
    print("[contacts_sync]", *args)


def _row_field(row, key, idx):
    """兼容两种行形态（L8）：dict / sqlite3.Row 按列名取，tuple 按下标取
    （SELECT 不设 row_factory 时 sqlite3 默认返回 tuple）。"""
    try:
        return row[key]
    except (TypeError, KeyError, IndexError):
        return row[idx]


def _optional(row, key, idx):
    try:
        return _row_field(row, key, idx)
    except (TypeError, KeyError, IndexError):
        return None


def relationship(row, username):
    """仅使用明确的布尔关系字段。旧库缺字段时不从类型码或最后互动时间猜测。"""
    if username.endswith('@chatroom'):
        return 'group'
    if username == 'filehelper':
        return 'service'
    deleted = _optional(row, 'is_deleted', 5)
    friend = _optional(row, 'is_friend', 4)
    if deleted == 1:
        return 'deleted'
    if friend == 0:
        return 'non_friend'
    return 'friend' if friend == 1 else 'unknown'


def contact_columns(conn):
    # 查询和同步共享投影，缺列不能让整个旧版通讯录降级成前 50 条。
    fields = {row[1] for row in conn.execute('PRAGMA table_info(contact)').fetchall()
              if not isinstance(row, dict) and len(row) >= 2}
    alias = 'alias' if 'alias' in fields else "''"
    flags = [field if field in fields else 'NULL AS ' + field for field in ('is_friend', 'is_deleted')]
    return 'username, nick_name, remark, ' + alias + ' AS alias, ' + ', '.join(flags), alias


def collect(db, limit=MAX_CONTACTS, log=None, status=None):
    """从 WeChatDB 取私聊联系人 + 群；任何一步失败都只是少一部分，不抛。"""
    log = log or _fallback_log
    status = status if status is not None else {}
    status.update(complete=True, source="database", excluded=0)
    items = []
    seen = set()

    def push(item):
        if item is None:
            status["complete"] = False
            return
        if item and item["wxid"] not in seen and len(items) < limit:
            seen.add(item["wxid"])
            items.append(item)
        elif item and item["wxid"] not in seen:
            status["complete"] = False

    # 群先收：群只有几十个，而且黑名单/白名单都要用；先收群不会被几千个联系人挤掉
    try:
        for group in db.get_groups() or []:
            push(normalize_item(group.get("username"), group.get("name"), "", True))
    except Exception:
        status["complete"] = False

    # 私聊联系人：优先直连 contact.db（能拿全量），失败再退回 search_contact 的模糊查询
    rows = []
    read_ok = False
    try:
        conn = db._contact_conn()          # 私有方法，但这是库内唯一的全量入口
        if conn:
            try:
                projection, _ = contact_columns(conn)
                rows = conn.execute(
                    "SELECT " + projection + " FROM contact LIMIT ?", (limit + 1,)
                ).fetchall()
                if len(rows) > limit:
                    status["complete"] = False
                read_ok = True
            finally:
                conn.close()
    except Exception:
        rows = []
        read_ok = False
    if not read_ok:
        status.update(complete=False, source="search_fallback")
        try:
            rows = db.search_contact("")   # LIKE '%%'，最多 50 条，聊胜于无
        except Exception:
            rows = []
    bad = 0
    for row in rows:
        try:
            item = normalize_item(_row_field(row, "username", 0),
                                  _row_field(row, "nick_name", 1),
                                  _row_field(row, "remark", 2),
                                  wechat_id=_optional(row, "alias", 3))
            if item:
                item["relationship"] = relationship(row, item["wxid"])
                if item["relationship"] in ("deleted", "non_friend"):
                    status["excluded"] += 1
                    continue
            push(item)
        except Exception as exc:                      # noqa: BLE001
            # 以前字典式取行在 tuple 行上抛 TypeError、被这里静默吞光，
            # 联系人整个丢失还没人知道（L8）：记一行异常、带计数，继续下一行。
            status["complete"] = False
            bad += 1
            log("联系人行解析失败（累计 %d 行） type=%s" % (bad, type(exc).__name__))
            continue

    return items


def payload(db, at_ms, limit=MAX_CONTACTS, log=None):
    """给 POST /api/wechat/contacts/sync 的请求体。"""
    account = ""
    try:
        account = _clean(getattr(db, "wxid", "") or "", 120)
    except Exception:
        account = ""
    status = {}
    items = collect(db, limit, log, status)
    return {"account": account, "at": int(at_ms), "items": items, **status}
