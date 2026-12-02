import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../services/hot_update.dart';
import '../services/media_cache.dart';
import '../theme/ios_theme.dart';

class SettingsScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final VoidCallback? onChangeServer;

  const SettingsScreen({
    super.key,
    required this.api,
    this.onChangeServer,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  UserProfile? _profile;
  bool _checking = false;
  bool _downloadingApk = false;
  bool _clearingCache = false;
  int _downloadPct = 0;
  String _updateInfo = '';
  String _cacheInfo = '';

  @override
  void initState() {
    super.initState();
    _updateInfo = 'v$kAppVersion';
    _cacheInfo = IOSTheme.tr('计算中...', 'Calculating...');
    MediaCacheService.instance.revision.addListener(_refreshCacheStats);
    _refreshAll();
    _checkUpdate(silent: true);
  }

  @override
  void dispose() {
    MediaCacheService.instance.revision.removeListener(_refreshCacheStats);
    super.dispose();
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      _refreshProfile(),
      _refreshCacheStats(),
    ]);
  }

  Future<void> _refreshProfile() async {
    try {
      final me = await widget.api.getMe();
      if (!mounted) return;
      setState(() => _profile = me);
    } catch (_) {}
  }

  Future<void> _refreshCacheStats() async {
    final s = await MediaCacheService.instance.stats();
    if (!mounted) return;
    setState(() {
      _cacheInfo = '${MediaCacheService.formatBytes(s.totalBytes)} (${s.fileCount})';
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
        _cacheInfo = '${IOSTheme.tr('已清理', 'Cleared')} ${MediaCacheService.formatBytes(freed)} · ${MediaCacheService.formatBytes(s.totalBytes)} (${s.fileCount})';
      });
    } finally {
      if (mounted) setState(() => _clearingCache = false);
    }
  }

  Future<void> _checkUpdate({bool silent = false}) async {
    if (_checking || _downloadingApk) return;
    if (!silent) {
      setState(() {
        _checking = true;
        _updateInfo = IOSTheme.tr('检查中...', 'Checking...');
      });
    }
    try {
      final svc = HotUpdateService(baseUrl: widget.api.baseUrl);
      final res = await svc.checkAndApply();
      if (!mounted) return;
      setState(() {
        _updateInfo = res.hasApkUpdate
            ? '${IOSTheme.tr('新版本', 'New')} ${res.latestVersion}'
            : '${IOSTheme.tr('最新版', 'Latest')} ${res.currentVersion}';
      });
      if (!silent && res.hasApkUpdate) {
        await _startSilentDownload(res.downloadUrl);
      }
    } catch (e) {
      if (!silent && mounted) {
        setState(() => _updateInfo = '${IOSTheme.tr('失败', 'Failed')}: $e');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _startSilentDownload(String url) async {
    if (_downloadingApk) return;
    setState(() {
      _downloadingApk = true;
      _downloadPct = 0;
      _updateInfo = '${IOSTheme.tr('下载中', 'Downloading')} 0%';
    });
    try {
      await HotUpdateService.downloadAndInstallApk(
        url,
        onProgress: (pct) {
          if (mounted) {
            setState(() {
              _downloadPct = pct;
              _updateInfo = '${IOSTheme.tr('下载中', 'Downloading')} $pct%';
            });
          }
        },
      );
      if (mounted) {
        setState(() => _updateInfo = IOSTheme.tr('已拉起安装器', 'Installer opened'));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _updateInfo = '${IOSTheme.tr('更新失败', 'Update failed')}: $e');
      }
    } finally {
      if (mounted) setState(() => _downloadingApk = false);
    }
  }

  Widget _buildAccountCard() {
    return ValueListenableBuilder<UserProfile?>(
      valueListenable: MeshImageApiClient.sharedProfile,
      builder: (context, shared, _) {
        final p = shared ?? _profile;
        final name = (p != null && p.username.isNotEmpty) ? p.username : '...';
        final initial = name.isNotEmpty ? name.substring(0, 1).toUpperCase() : 'U';
        final ratio = p?.usageRatio ?? 0.0;
        final usedStr = MediaCacheService.formatBytes(p?.usedBytes ?? 0);
        final quotaStr = MediaCacheService.formatBytes(p?.quotaBytes ?? 0);
        final freeStr = MediaCacheService.formatBytes(p?.freeBytes ?? 0);
        final barColor = ratio >= 0.95
            ? IOSTheme.dangerRed
            : (ratio >= 0.8 ? IOSTheme.archiveAmber : IOSTheme.accentBlue);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: IOSTheme.card(
        color: IOSTheme.bgElev,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(colors: [IOSTheme.accentBlue, IOSTheme.accentPurple]),
                    borderRadius: BorderRadius.circular(23),
                  ),
                  alignment: Alignment.center,
                  child: (p != null && p.avatarUrl.isNotEmpty)
                      ? ClipOval(
                          child: Image.network(p.avatarUrl, width: 46, height: 46, fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Text(initial, style: const TextStyle(color: CupertinoColors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                          ),
                        )
                      : Text(initial, style: const TextStyle(color: CupertinoColors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(name, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary)),
                          const SizedBox(width: 6),
                          if (p != null)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: IOSTheme.bgActive,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '${p.role == 'admin' ? IOSTheme.tr('管理员', 'admin') : IOSTheme.tr('用户', 'user')} · ${p.tier}',
                                style: TextStyle(fontSize: 10, color: IOSTheme.textDim, fontWeight: FontWeight.w600),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        [
                          if (p?.email.isNotEmpty == true) p!.email,
                          if (p?.lastLoginRegion.isNotEmpty == true) p!.lastLoginRegion,
                        ].join(' · '),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${IOSTheme.tr('已用', 'Used')} $usedStr / $quotaStr',
                  style: TextStyle(fontSize: 12, color: IOSTheme.textPrimary, fontWeight: FontWeight.w600),
                ),
                Text(
                  '${IOSTheme.tr('可用', 'Free')} $freeStr',
                  style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Container(
                height: 7,
                width: double.infinity,
                color: IOSTheme.bgBase,
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: ratio.clamp(0.0, 1.0),
                  child: Container(color: barColor),
                ),
              ),
            ),
          ],
        ),
      ),
    );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.8)),
        middle: Text(IOSTheme.tr('设置', 'Settings'), style: TextStyle(color: IOSTheme.textPrimary)),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          minSize: 28,
          onPressed: _refreshAll,
          child: const Icon(CupertinoIcons.refresh, size: 19),
        ),
      ),
      child: SafeArea(
        child: CustomScrollView(
          slivers: [
            CupertinoSliverRefreshControl(onRefresh: _refreshAll),
            SliverToBoxAdapter(child: _buildAccountCard()),
            SliverToBoxAdapter(
              child: CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('外观与语言', 'Appearance'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: Icon(
                      IOSTheme.isDark ? CupertinoIcons.moon_fill : CupertinoIcons.sun_max_fill,
                      color: IOSTheme.accentBlue,
                    ),
                    title: Text(IOSTheme.tr('主题', 'Theme'), style: TextStyle(color: IOSTheme.textPrimary)),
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
                    title: Text(IOSTheme.tr('语言', 'Language'), style: TextStyle(color: IOSTheme.textPrimary)),
                    additionalInfo: Text(
                      IOSTheme.isEn ? 'English' : '中文',
                      style: TextStyle(color: IOSTheme.textDim),
                    ),
                    trailing: const CupertinoListTileChevron(),
                    onTap: IOSTheme.toggleLanguage,
                  ),
                ],
              ),
            ),
            SliverToBoxAdapter(
              child: CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('服务器', 'Server'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.cloud, color: IOSTheme.accentBlue),
                    title: Text(IOSTheme.tr('服务器地址', 'Server URL'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(widget.api.baseUrl, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                    trailing: const CupertinoListTileChevron(),
                    onTap: widget.onChangeServer,
                  ),
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.square_arrow_left, color: IOSTheme.dangerRed),
                    title: Text(
                      IOSTheme.tr('退出 / 切换', 'Sign Out'),
                      style: const TextStyle(color: IOSTheme.dangerRed),
                    ),
                    onTap: widget.onChangeServer,
                  ),
                ],
              ),
            ),
            SliverToBoxAdapter(
              child: CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('缓存', 'Cache'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.tray_full, color: IOSTheme.accentBlue),
                    title: Text(IOSTheme.tr('图片缓存', 'Image Cache'), style: TextStyle(color: IOSTheme.textPrimary)),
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
                              IOSTheme.tr('清除缓存', 'Clear'),
                              style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                    ),
                  ),
                ],
              ),
            ),
            SliverToBoxAdapter(
              child: CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('更新', 'Update'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.arrow_down_circle, color: IOSTheme.accentBlue),
                    title: Text(IOSTheme.tr('检查更新', 'Check Update'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(_updateInfo, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                    trailing: (_checking || _downloadingApk)
                        ? const CupertinoActivityIndicator()
                        : const CupertinoListTileChevron(),
                    onTap: (_checking || _downloadingApk) ? null : () => _checkUpdate(silent: false),
                  ),
                ],
              ),
            ),
            const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
          ],
        ),
      ),
    );
  }
}
