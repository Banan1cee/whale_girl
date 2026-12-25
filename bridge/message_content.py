"""Bounded, envelope-aware summaries; no attachment reads or URL requests."""
import re
import xml.etree.ElementTree as ET
from urllib.parse import urlsplit


def _text(value, limit=240):
    return re.sub(r'[\x00-\x1f]+', ' ', str(value or '')).strip()[:limit]


def summarize(content):
    if not isinstance(content, str) or len(content.encode('utf-8')) > 128 * 1024:
        return None
    raw = content.strip()
    if not raw.startswith('<') or '<!DOCTYPE' in raw.upper() or '<!ENTITY' in raw.upper():
        return None
    try:
        root = ET.fromstring(raw)
    except (ET.ParseError, ValueError):
        return None
    if root.tag not in ('msg', 'appmsg', 'location'):
        return None
    if root.tag == 'msg' and root.get('nickname') and root.get('username'):
        return '分享了一张个人名片：' + _text(root.get('nickname'))
    location = root if root.tag == 'location' else root.find('location')
    if location is not None:
        try:
            lat, lon = float(location.get('x', 'nan')), float(location.get('y', 'nan'))
            if not (-90 <= lat <= 90 and -180 <= lon <= 180):
                return None
        except ValueError:
            return None
        label = _text(location.get('poiname'))
        address = _text(location.get('label'))
        return '分享了位置：%s %s（纬度 %.6f，经度 %.6f）' % (label, address, lat, lon)
    if len(root.findall('appmsg')) > 1:
        return None
    app = root if root.tag == 'appmsg' else root.find('appmsg')
    if app is None:
        return None
    kind = _text(app.findtext('type'))
    title = _text(app.findtext('title'))
    if kind == '6':
        ext = _text(app.findtext('appattach/fileext'), 24)
        size = _text(app.findtext('appattach/totallen'), 24)
        size_text = ('，%s 字节' % size) if size.isdigit() and len(size) <= 18 else ''
        return '分享了文件：%s%s%s（仅文件信息，未读取内容）' % (title or '未命名', ('，类型 ' + ext) if ext else '', size_text)
    if kind == '5':
        url = _text(app.findtext('url'), 2048)
        try:
            parsed = urlsplit(url)
            if parsed.scheme.lower() not in ('https', 'http') or not parsed.netloc:
                return None
        except ValueError:
            return None
        return '分享了一个链接：%s %s' % (title, url)
    if kind == '19':
        return '分享了合并聊天记录：%s（未展开记录内容）' % (title or '聊天记录')
    return None
