import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import '../services/api_client.dart';
import '../services/app_logger.dart';
import '../services/diagnostic_logger.dart';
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
  bool _uploadingLogs = false;
  int _downloadPct = 0;
  String _updateInfo = '';
  String _cacheInfo = '';
  String _logUploadInfo = '';
  int _bufferedLogCount = 0;

  @override
  void initState() {
    super.initState();
    _updateInfo = 'v$kAppVersion';
    _cacheInfo = IOSTheme.tr('计算中...', 'Calculating...');
    _logUploadInfo = AppLogger.instance.statusNotifier.value;
    AppLogger.instance.statusNotifier.addListener(_onLogStatusChanged);
    MediaCacheService.instance.revision.addListener(_refreshCacheStats);
    _refreshAll();
    _checkUpdate(silent: true);
  }

  @override
  void dispose() {
    AppLogger.instance.statusNotifier.removeListener(_onLogStatusChanged);
    MediaCacheService.instance.revision.removeListener(_refreshCacheStats);
    super.dispose();
  }

  void _onLogStatusChanged() {
    if (!mounted) return;
    setState(() {
      _logUploadInfo = AppLogger.instance.statusNotifier.value;
    });
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      _refreshProfile(),
      _refreshCacheStats(),
      _refreshLogCount(),
    ]);
  }

  Future<void> _refreshLogCount() async {
    final lines = await AppLogger.instance.snapshotLines();
    if (!mounted) return;
    setState(() {
      _bufferedLogCount = lines.length;
    });
  }

  Future<void> _uploadDiagnosticLogs() async {
    if (_uploadingLogs) return;
    setState(() {
      _uploadingLogs = true;
      _logUploadInfo = IOSTheme.tr('正在采集相册结构并上报...', 'Collecting & uploading...');
    });
    try {
      final res = await AppLogger.instance.uploadLogs(
        widget.api,
        reason: 'manual',
        includeDeviceProbe: true,
        summary: 'manual upload from settings',
      );
      if (!mounted) return;
      final cnt = res['accepted_lines'] ?? 0;
      final id = res['id'] ?? '';
      setState(() {
        _logUploadInfo = IOSTheme.tr('已上报 $cnt 条日志 (#$id)', 'Uploaded $cnt lines (#$id)');
      });
      await _refreshLogCount();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _logUploadInfo = '${IOSTheme.tr('上报失败', 'Upload failed')}: $e';
      });
    } finally {
      if (mounted) setState(() => _uploadingLogs = false);
    }
  }

  Future<void> _showLogViewer() async {
    final lines = await AppLogger.instance.snapshotLines();
    if (!mounted) return;
    final text = lines.isEmpty
        ? IOSTheme.tr('暂无本地诊断日志（可先点击“立即上报”采集设备相册信息）', 'No local logs yet.')
        : lines.reversed.take(120).join('\n');
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => Container(
        height: 460,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
        decoration: BoxDecoration(
          color: IOSTheme.bgPanel,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    IOSTheme.tr('本地诊断日志 (${lines.length})', 'Local Logs (${lines.length})'),
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                  ),
                  Row(
                    children: [
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minSize: 28,
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: lines.join('\n')));
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        },
                        child: Text(IOSTheme.tr('复制', 'Copy'), style: const TextStyle(fontSize: 13)),
                      ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minSize: 28,
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: Text(IOSTheme.tr('关闭', 'Close'), style: const TextStyle(fontSize: 13)),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: IOSTheme.bgBase,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: IOSTheme.border, width: 0.7),
                  ),
                  child: SingleChildScrollView(
                    child: Text(
                      text,
                      style: TextStyle(fontSize: 11, height: 1.4, color: IOSTheme.textDim, fontFamily: 'monospace'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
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

  Future<void> _uploadDiagLogs() async {
    final count = await DiagnosticLogger.instance.uploadToServer(
      baseUrl: widget.api.baseUrl,
      authHeaders: widget.api.authHeaders(),
      userId: _profile?.id,
    );
    if (mounted) {
      setState(() => _updateInfo = count > 0
          ? IOSTheme.tr('已上报 $count 条日志', 'Uploaded $count log entries')
          : IOSTheme.tr('暂无日志或上报失败', 'No logs or upload failed'));
    }
  }

  void _showDiagLogViewer() {
    final entries = DiagnosticLogger.instance.entries;
    showCupertinoModalPopup(
      context: context,
      builder: (ctx) => CupertinoPageScaffold(
        navigationBar: CupertinoNavigationBar(
          backgroundColor: IOSTheme.barBackground,
          middle: Text(IOSTheme.tr('诊断日志', 'Diagnostic Logs')),
          trailing: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(IOSTheme.tr('关闭', 'Close')),
          ),
        ),
        child: SafeArea(
          child: entries.isEmpty
              ? Center(
                  child: Text(
                    IOSTheme.tr('暂无日志', 'No log entries'),
                    style: TextStyle(color: IOSTheme.textDim),
                  ),
                )
              : ListView.builder(
                  itemCount: entries.length,
                  itemBuilder: (_, i) {
                    final e = entries[entries.length - 1 - i]; // newest first
                    final Color levelColor;
                    if (e.level == DiagLevel.error) {
                      levelColor = CupertinoColors.destructiveRed;
                    } else if (e.level == DiagLevel.warn) {
                      levelColor = CupertinoColors.systemOrange;
                    } else if (e.level == DiagLevel.info) {
                      levelColor = CupertinoColors.activeBlue;
                    } else {
                      levelColor = IOSTheme.textDim;
                    }
                    final timeStr = '${e.timestamp.hour.toString().padLeft(2, '0')}:${e.timestamp.minute.toString().padLeft(2, '0')}:${e.timestamp.second.toString().padLeft(2, '0')}';
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(timeStr, style: TextStyle(fontSize: 11, color: IOSTheme.textDim, fontFamily: 'Menlo')),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                decoration: BoxDecoration(
                                  color: levelColor.withOpacity(0.15),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                                child: Text(
                                  e.level.name.toUpperCase(),
                                  style: TextStyle(fontSize: 9, color: levelColor, fontWeight: FontWeight.w600),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '[${e.tag}]',
                                  style: TextStyle(fontSize: 11, color: IOSTheme.textFaint, fontFamily: 'Menlo'),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(e.message, style: TextStyle(fontSize: 13, color: IOSTheme.textPrimary)),
                          if (e.extra.isNotEmpty)
                            Text(
                              e.extra.entries.map((kv) => '${kv.key}: ${kv.value}').join(', '),
                              style: TextStyle(fontSize: 11, color: IOSTheme.textDim, fontFamily: 'Menlo'),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          Container(height: 0.5, margin: const EdgeInsets.only(top: 4), color: IOSTheme.border),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ),
    );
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
                header: Text(IOSTheme.tr('外观', 'Appearance'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: Icon(
                      IOSTheme.isDark ? CupertinoIcons.moon_fill : CupertinoIcons.sun_max_fill,
                      color: IOSTheme.accentBlue,
                    ),
                    title: Text(IOSTheme.tr('主题', 'Theme'), style: TextStyle(color: IOSTheme.textPrimary)),
                    additionalInfo: Text(
                      IOSTheme.isDark ? IOSTheme.tr('深色', 'Dark') : IOSTheme.tr('浅色', 'Light'),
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
                    title: Text(IOSTheme.tr('地址', 'URL'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(widget.api.baseUrl, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                    trailing: const CupertinoListTileChevron(),
                    onTap: widget.onChangeServer,
                  ),
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.square_arrow_left, color: IOSTheme.dangerRed),
                    title: Text(
                      IOSTheme.tr('退出登录', 'Sign Out'),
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
                    title: Text(IOSTheme.tr('本地缓存', 'Cache'), style: TextStyle(color: IOSTheme.textPrimary)),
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
                              IOSTheme.tr('清理', 'Clear'),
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
                header: Text(IOSTheme.tr('诊断日志', 'Diagnostics'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    title: Text(IOSTheme.tr('查看日志', 'View Logs'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(
                      '${DiagnosticLogger.instance.entries.length} ${IOSTheme.tr('条记录', 'entries')}',
                      style: TextStyle(color: IOSTheme.textDim, fontSize: 12),
                    ),
                    trailing: const CupertinoListTileChevron(),
                    onTap: () => _showDiagLogViewer(),
                  ),
                  CupertinoListTile(
                    title: Text(IOSTheme.tr('上报日志', 'Upload Logs'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(
                      IOSTheme.tr('发送诊断日志到服务器', 'Send diagnostic logs to server'),
                      style: TextStyle(color: IOSTheme.textDim, fontSize: 12),
                    ),
                    onTap: () => _uploadDiagLogs(),
                  ),
                  CupertinoListTile(
                    title: Text(IOSTheme.tr('复制日志', 'Copy Logs'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(
                      IOSTheme.tr('复制到剪贴板', 'Copy to clipboard'),
                      style: TextStyle(color: IOSTheme.textDim, fontSize: 12),
                    ),
                    onTap: () {
                      final text = DiagnosticLogger.instance.exportAsText();
                      Clipboard.setData(ClipboardData(text: text));
                      if (mounted) {
                        setState(() => _updateInfo = IOSTheme.tr('日志已复制', 'Logs copied'));
                      }
                    },
                  ),
                  CupertinoListTile(
                    title: Text(IOSTheme.tr('清空日志', 'Clear Logs'), style: TextStyle(color: CupertinoColors.destructiveRed)),
                    onTap: () async {
                      await DiagnosticLogger.instance.clear();
                      if (mounted) setState(() {});
                    },
                  ),
                ],
              ),
            ),
            SliverToBoxAdapter(
              child: CupertinoListSection.insetGrouped(
                header: Text(IOSTheme.tr('更新', 'Update'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.arrow_down_circle, color: IOSTheme.accentBlue),
                    title: Text(IOSTheme.tr('版本更新', 'Update'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(_updateInfo, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                    trailing: (_checking || _downloadingApk)
                        ? const CupertinoActivityIndicator()
                        : const CupertinoListTileChevron(),
                    onTap: (_checking || _downloadingApk) ? null : () => _checkUpdate(silent: false),
                  ),
                ],
              ),
            ),
            SliverToBoxAdapter(
              child: CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('诊断', 'Diagnostics'), style: TextStyle(color: IOSTheme.textDim)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.arrow_up_doc, color: IOSTheme.accentBlue),
                    title: Text(IOSTheme.tr('上报诊断日志', 'Upload Diagnostic Logs'), style: TextStyle(color: IOSTheme.textPrimary)),
                    subtitle: Text(
                      _logUploadInfo.isNotEmpty
                          ? _logUploadInfo
                          : IOSTheme.tr('包含相册路径探测与下载归位记录（共 $_bufferedLogCount 条）', 'Includes album probe & download traces ($_bufferedLogCount lines)'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: IOSTheme.textDim, fontSize: 12),
                    ),
                    trailing: _uploadingLogs
                        ? const CupertinoActivityIndicator()
                        : const CupertinoListTileChevron(),
                    onTap: _uploadingLogs ? null : _uploadDiagnosticLogs,
                  ),
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: const Icon(CupertinoIcons.doc_text_search, color: IOSTheme.accentPurple),
                    title: Text(IOSTheme.tr('查看本地日志', 'View Local Logs'), style: TextStyle(color: IOSTheme.textPrimary)),
                    additionalInfo: Text('$_bufferedLogCount', style: TextStyle(color: IOSTheme.textDim)),
                    trailing: const CupertinoListTileChevron(),
                    onTap: _showLogViewer,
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
