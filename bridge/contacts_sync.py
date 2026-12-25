"""联系人清单同步（桥接侧）。

wxid 只有微信自己的库里读得到，所以由桥接把「联系人 + 群」的精简清单推给服务端，
启动器再用它做白名单 / 黑名单的选择器。

这里只做两件事：从 DB 取数（容错）、按协议整理成 [{wxid,name,remark,isGroup}]。
推送由 engine 调用服务端的 /api/wechat/contacts/sync 完成。
"""
import sqlite3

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


def _row_alias(row):
    try:
        return _row_field(row, "alias", 3)
    except (TypeError, KeyError, IndexError):
        return ""


def collect(db, limit=MAX_CONTACTS, log=None, status=None):
    """从 WeChatDB 取私聊联系人 + 群；任何一步失败都只是少一部分，不抛。"""
    log = log or _fallback_log
    status = status if status is not None else {}
    status.update(complete=True, source="database")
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
                try:
                    rows = conn.execute(
                        "SELECT username, nick_name, remark, alias FROM contact LIMIT ?", (limit + 1,)
                    ).fetchall()
                except sqlite3.OperationalError as exc:
                    if "no such column: alias" not in str(exc).lower():
                        raise
                    rows = conn.execute(
                        "SELECT username, nick_name, remark FROM contact LIMIT ?", (limit + 1,)
                    ).fetchall()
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
            push(normalize_item(_row_field(row, "username", 0),
                                _row_field(row, "nick_name", 1),
                                _row_field(row, "remark", 2),
                                wechat_id=_row_alias(row)))
        except Exception as exc:                      # noqa: BLE001
            # 以前字典式取行在 tuple 行上抛 TypeError、被这里静默吞光，
            # 联系人整个丢失还没人知道（L8）：记一行异常、带计数，继续下一行。
            status["complete"] = False
            bad += 1
            log("联系人行解析失败（累计 %d 行）：%r" % (bad, exc))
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
