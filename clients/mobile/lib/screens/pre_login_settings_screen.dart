import 'package:flutter/cupertino.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/hot_update.dart';
import '../services/media_cache.dart';
import '../theme/ios_theme.dart';
import 'server_setup_screen.dart';

class PreLoginSettingsScreen extends StatefulWidget {
  final String initialServerUrl;
  final ValueChanged<String>? onServerUrlSaved;

  const PreLoginSettingsScreen({
    super.key,
    this.initialServerUrl = '',
    this.onServerUrlSaved,
  });

  @override
  State<PreLoginSettingsScreen> createState() => _PreLoginSettingsScreenState();
}

class _PreLoginSettingsScreenState extends State<PreLoginSettingsScreen> {
  static const String _keyUrl = 'meshimage_server_url';
  static const String _defaultApkUrl =
      'https://github.com/liyuliang/meshimage/releases/latest/download/meshimage-android.apk';

  late final TextEditingController _serverCtrl;
  bool _checking = false;
  bool _downloading = false;
  bool _clearingCache = false;
  int _downloadPct = 0;
  String _statusText = '';
  String _cacheInfo = '';

  @override
  void initState() {
    super.initState();
    _serverCtrl = TextEditingController(text: widget.initialServerUrl);
    _statusText = '${IOSTheme.tr('当前版本', 'Current version')}: $kAppVersion';
    _cacheInfo = IOSTheme.tr('计算中...', 'Calculating...');
    _refreshCacheStats();
  }

  Future<void> _refreshCacheStats() async {
    final s = await MediaCacheService.instance.stats();
    if (!mounted) return;
    setState(() {
      _cacheInfo = '${MediaCacheService.formatBytes(s.totalBytes)} (${s.fileCount} ${IOSTheme.tr('个文件', 'files')})';
    });
  }

  Future<void> _clearCache() async {
    if (_clearingCache) return;
    setState(() => _clearingCache = true);
    try {
      final freed = await MediaCacheService.instance.clearCache();
      final s = await MediaCacheService.instance.stats();
      if (!mounted) return;
      setState(() {
        _cacheInfo = '${IOSTheme.tr('已清理', 'Cleared')} ${MediaCacheService.formatBytes(freed)} · ${MediaCacheService.formatBytes(s.totalBytes)} (${s.fileCount} ${IOSTheme.tr('个文件', 'files')})';
      });
    } finally {
      if (mounted) setState(() => _clearingCache = false);
    }
  }

  Future<String> _saveServerUrl() async {
    final normalized = normalizeServerUrl(_serverCtrl.text);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyUrl, normalized);
    widget.onServerUrlSaved?.call(normalized);
    if (mounted) {
      setState(() {
        _serverCtrl.text = normalized;
        _statusText = normalized.isEmpty
            ? IOSTheme.tr('已清空控制面地址', 'Server URL cleared')
            : '${IOSTheme.tr('已保存控制面地址', 'Saved server URL')}: $normalized';
      });
    }
    return normalized;
  }

  Future<void> _checkUpdate() async {
    if (_checking || _downloading) return;
    final base = await _saveServerUrl();
    if (base.isEmpty) {
      await _downloadAndInstall(_defaultApkUrl);
      return;
    }
    setState(() {
      _checking = true;
      _statusText = IOSTheme.tr('正在检查更新...', 'Checking for updates...');
    });
    try {
      final svc = HotUpdateService(baseUrl: base);
      final res = await svc.checkAndApply();
      if (!mounted) return;
      if (res.hasApkUpdate) {
        setState(() => _checking = false);
        await _downloadAndInstall(res.downloadUrl);
        return;
      }
      setState(() {
        _statusText = '${IOSTheme.tr('已是最新版', 'Up to date')}: ${res.currentVersion}';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = '${IOSTheme.tr('检查更新失败', 'Update check failed')}: $e');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _downloadAndInstall(String url) async {
    if (_downloading) return;
    setState(() {
      _downloading = true;
      _downloadPct = 0;
      _statusText = IOSTheme.tr('发现新版本，正在后台静默下载 0%...', 'Downloading update 0%...');
    });
    try {
      await HotUpdateService.downloadAndInstallApk(
        url,
        onProgress: (pct) {
          if (mounted) {
            setState(() {
              _downloadPct = pct;
              _statusText = IOSTheme.tr('正在后台静默下载 $pct%...', 'Downloading update $pct%...');
            });
          }
        },
      );
      if (mounted) {
        setState(() => _statusText = IOSTheme.tr('下载完成，已拉起系统安装器', 'Download complete, installer launched'));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = '${IOSTheme.tr('静默更新失败', 'Update failed')}: $e');
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([IOSTheme.darkMode, IOSTheme.isEnglish]),
      builder: (context, _) => CupertinoPageScaffold(
        backgroundColor: IOSTheme.bgBase,
        navigationBar: CupertinoNavigationBar(
          backgroundColor: IOSTheme.barBackground,
          border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.8)),
          middle: Text(IOSTheme.tr('设置', 'Settings'), style: TextStyle(color: IOSTheme.textPrimary)),
        ),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('外观与语言', 'Appearance & Language'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: Icon(
                      IOSTheme.isDark ? CupertinoIcons.moon_fill : CupertinoIcons.sun_max_fill,
                      color: IOSTheme.accentBlue,
                    ),
                    title: Text(IOSTheme.tr('主题模式', 'Theme'), style: TextStyle(color: IOSTheme.textPrimary)),
                    additionalInfo: Text(
                      IOSTheme.isDark ? IOSTheme.tr('黑夜', 'Dark') : IOSTheme.tr('白天', 'Light'),
                      style: TextStyle(color: IOSTheme.textDim),
                    ),
                    trailing: CupertinoSwitch(
                      value: IOSTheme.isDark,
                      activeColor: IOSTheme.accentBlue,
                      onChanged: (_) => IOSTheme.toggleDarkMode(),
                    ),
                  ),
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.globe, color: IOSTheme.accentBlue),
                    title: Text(IOSTheme.tr('语言 / Language', 'Language / 语言'), style: TextStyle(color: IOSTheme.textPrimary)),
                    additionalInfo: Text(
                      IOSTheme.isEn ? 'English' : '简体中文',
                      style: TextStyle(color: IOSTheme.textDim),
                    ),
                    trailing: const CupertinoListTileChevron(),
                    onTap: IOSTheme.toggleLanguage,
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: IOSTheme.card(
                  color: IOSTheme.bgPanel,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(IOSTheme.tr('控制面服务器地址', 'Control Plane URL'), style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
                      const SizedBox(height: 8),
                      CupertinoTextField(
                        controller: _serverCtrl,
                        placeholder: '192.168.1.100:8080',
                        placeholderStyle: TextStyle(color: IOSTheme.textFaint, fontSize: 13),
                        style: TextStyle(color: IOSTheme.textPrimary, fontSize: 14),
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: IOSTheme.bgBase,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: IOSTheme.borderStrong, width: 1),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: CupertinoButton(
                          color: IOSTheme.accentBlue,
                          borderRadius: BorderRadius.circular(8),
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          onPressed: _saveServerUrl,
                          child: Text(IOSTheme.tr('保存服务器地址', 'Save Server URL'), style: const TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w600, fontSize: 14)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('图片缓存', 'Image Cache'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.tray_full, color: IOSTheme.accentBlue),
                    title: Text(IOSTheme.tr('已缓存图片与缩略图', 'Cached Photos & Thumbnails'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(_cacheInfo, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                    trailing: CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      minSize: 28,
                      color: IOSTheme.dangerRed.withOpacity(0.14),
                      borderRadius: BorderRadius.circular(8),
                      onPressed: _clearingCache ? null : _clearCache,
                      child: _clearingCache
                          ? const CupertinoActivityIndicator(radius: 8)
                          : Text(
                              IOSTheme.tr('清除缓存', 'Clear Cache'),
                              style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                    ),
                  ),
                ],
              ),
              CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('应用更新', 'App Update'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.arrow_down_circle, color: IOSTheme.accentBlue),
                    title: Text(IOSTheme.tr('检查更新', 'Check Update'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(
                      _downloading
                          ? IOSTheme.tr('正在后台静默下载 $_downloadPct%...', 'Downloading $_downloadPct%...')
                          : _statusText,
                      style: TextStyle(color: IOSTheme.textDim, fontSize: 12),
                    ),
                    trailing: (_checking || _downloading)
                        ? const CupertinoActivityIndicator()
                        : const CupertinoListTileChevron(),
                    onTap: (_checking || _downloading) ? null : _checkUpdate,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
