/// 本地相册音频列表的过滤规则：**不展示 OGG 格式的音乐文件**。
///
/// 系统媒体库（MediaStore）会把 `.ogg` / `.oga` 以及 `audio/ogg` 这类文件
/// 一并归到音频里，而本地相册只需要常见音乐格式；铃声、提示音之类的小
/// OGG 文件混进列表很碍事，所以在拉取音频分页时直接跳过。
///
/// 判定只看两样东西：文件后缀与 MIME 类型，都是纯字符串函数，方便单测。
class LocalAudioFilter {
  LocalAudioFilter._();

  /// OGG 系扩展名（小写、不带点）
  static const Set<String> oggExtensions = {'ogg', 'oga', 'ogx'};

  /// 文件名是否 OGG 格式（取最后一个点之后的后缀，忽略大小写）
  static bool isOggName(String? name) {
    if (name == null) return false;
    final n = name.trim();
    if (n.isEmpty) return false;
    final dot = n.lastIndexOf('.');
    if (dot < 0 || dot == n.length - 1) return false;
    final ext = n.substring(dot + 1).toLowerCase();
    return oggExtensions.contains(ext);
  }

  /// MIME 是否 OGG 容器：`audio/ogg`、`audio/x-vorbis+ogg`、
  /// `application/ogg`、`audio/vorbis` 等
  static bool isOggMime(String? mimeType) {
    if (mimeType == null) return false;
    final m = mimeType.trim().toLowerCase();
    if (m.isEmpty) return false;
    return m.contains('ogg') || m.contains('vorbis');
  }

  /// 是否应该从本地相册的音频列表中隐藏
  static bool shouldHide({String? name, String? mimeType}) =>
      isOggMime(mimeType) || isOggName(name);
}
