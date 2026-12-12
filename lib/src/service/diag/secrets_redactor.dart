/// 输出脱敏。
///
/// Gateway 会把房间地址、玩家链接等外部可见信息回给调用方，
/// 其中的凭证一律替换为占位符，避免流进日志、对话或提交记录。
class SecretsRedactor {
  static const String placeholder = '***';

  static const Set<String> _secretKeys = <String>{
    'token',
    'gmtoken',
    'playertoken',
    'secret',
    'password',
    'passwd',
    'apikey',
    'accesskey',
  };

  /// 兜住凭证出现在 URL 或自由文本里的情况，例如 `?token=abc123`。
  static final RegExp _inlineSecret = RegExp(
    r'((?:token|secret|password|passwd|key)=)[^&#\s]+',
    caseSensitive: false,
  );

  static Object? redact(Object? value) {
    if (value is Map) {
      final result = <String, Object?>{};
      value.forEach((key, item) {
        final name = '$key'.toLowerCase().replaceAll('_', '');
        if (_secretKeys.contains(name) && item is String && item.isNotEmpty) {
          result['$key'] = placeholder;
          return;
        }
        result['$key'] = redact(item);
      });
      return result;
    }
    if (value is List) {
      return value.map(redact).toList();
    }
    if (value is String) {
      return redactString(value);
    }
    return value;
  }

  static String redactString(String value) {
    if (!value.contains('=')) {
      return value;
    }
    return value.replaceAllMapped(
      _inlineSecret,
      (match) => '${match[1]}$placeholder',
    );
  }
}
