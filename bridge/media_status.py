"""Best-effort diagnostics. Availability never overrides successful decoding."""
REASONS = {
    'no_local_copy': '本地没有图片副本',
    'original_partial': '原图缓存不完整',
    'mid_only': '只有中图缓存',
    'only_thumbnail': '只有缩略图缓存',
    'audio_not_downloaded': '微信尚未下载语音',
    'audio_missing_from_media_db': '媒体数据库缺少语音记录',
    'session_not_in_media_index': '媒体索引缺少会话',
    'no_server_id': '语音记录缺少服务端编号',
    'empty_blob': '语音缓存为空',
    'no_voice_row': '未找到匹配的语音记录',
    'ok': '缓存存在但下载或转换失败',
}


def diagnostic(media, kind, user, local_id, shard=None):
    try:
        if kind == 'image':
            method = getattr(media, 'image_status', None)
            if method is None:
                return '当前接口不支持图片状态诊断'
            status = method(user, int(local_id), shard=shard)
        elif shard:
            # voice_status lacks shard; never diagnose another shard's local_id.
            method = getattr(media, 'list_voice_status', None)
            if method is None:
                return '当前接口不支持分片语音诊断'
            rows = method(user, limit=500)
            status = next((r for r in rows if str(r.get('local_id')) == str(local_id) and r.get('shard') == shard), None)
            if status is None:
                return '近期记录中未找到匹配分片，语音状态未知'
        else:
            method = getattr(media, 'voice_status', None)
            if method is None:
                return '当前接口不支持语音状态诊断'
            status = method(user, int(local_id))
        return REASONS.get((status or {}).get('reason'), '媒体状态未知')
    except Exception as exc:
        return '媒体状态读取失败（%s）' % type(exc).__name__
