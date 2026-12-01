import 'package:flutter/cupertino.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/hot_update.dart';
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
  int _downloadPct = 0;
  String _statusText = '当前版本: $kAppVersion';
  UpdateCheckResult? _latestUpdate;

  @override
  void initState() {
    super.initState();
    _serverCtrl = TextEditingController(text: widget.initialServerUrl);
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
            ? '已清空控制面地址'
            : '已保存控制面地址: $normalized';
      });
    }
    return normalized;
  }

  Future<void> _checkUpdate() async {
    final base = await _saveServerUrl();
    if (base.isEmpty) {
      setState(() => _statusText = '未填写控制面地址，可直接点击下方按钮从 GitHub Release 更新');
      return;
    }
    setState(() {
      _checking = true;
      _statusText = '正在检查最新版本...';
    });
    try {
      final svc = HotUpdateService(baseUrl: base);
      final res = await svc.checkAndApply();
      if (!mounted) return;
      setState(() {
        _latestUpdate = res;
        _statusText = res.hasApkUpdate
            ? '发现新版本 ${res.latestVersion}（构建时间: ${res.buildTime}）'
            : '已是最新版 ${res.currentVersion}';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = '检查更新失败: $e');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _downloadAndInstall() async {
    if (_downloading) return;
    final url = _latestUpdate?.downloadUrl ?? _defaultApkUrl;
    setState(() {
      _downloading = true;
      _downloadPct = 0;
      _statusText = '正在后台下载安装包 0%...';
    });
    try {
      await HotUpdateService.downloadAndInstallApk(
        url,
        onProgress: (pct) {
          if (mounted) {
            setState(() {
              _downloadPct = pct;
              _statusText = '正在后台下载安装包 $pct%...';
            });
          }
        },
      );
      if (mounted) {
        setState(() => _statusText = '下载完成，已拉起系统安装器');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusText = '后台下载失败: $e');
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: const CupertinoNavigationBar(
        backgroundColor: Color(0xE6151822),
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.8)),
        middle: Text('设置与更新', style: TextStyle(color: IOSTheme.textPrimary)),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            IOSTheme.card(
              color: IOSTheme.bgElev,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('应用版本', style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
                  const SizedBox(height: 6),
                  Text(
                    kAppVersion,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                  ),
                  const SizedBox(height: 8),
                  Text(_statusText, style: const TextStyle(fontSize: 13, color: IOSTheme.textDim)),
                ],
              ),
            ),
            const SizedBox(height: 14),
            IOSTheme.card(
              color: IOSTheme.bgPanel,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('控制面服务器地址', style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
                  const SizedBox(height: 8),
                  CupertinoTextField(
                    controller: _serverCtrl,
                    placeholder: '192.168.1.100:8080 或 https://admin.example.com',
                    placeholderStyle: const TextStyle(color: IOSTheme.textFaint, fontSize: 13),
                    style: const TextStyle(color: IOSTheme.textPrimary, fontSize: 14),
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
                  Row(
                    children: [
                      Expanded(
                        child: CupertinoButton(
                          color: IOSTheme.accentBlue,
                          borderRadius: BorderRadius.circular(8),
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          onPressed: _saveServerUrl,
                          child: const Text('保存服务器地址', style: TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w600, fontSize: 13)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: CupertinoButton(
                          color: IOSTheme.bgHover,
                          borderRadius: BorderRadius.circular(8),
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          onPressed: _checking ? null : _checkUpdate,
                          child: _checking
                              ? const CupertinoActivityIndicator()
                              : const Text('检查新版本', style: TextStyle(color: IOSTheme.textPrimary, fontWeight: FontWeight.w600, fontSize: 13)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: CupertinoButton(
                      color: IOSTheme.bgHover,
                      borderRadius: BorderRadius.circular(8),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      onPressed: _downloading ? null : _downloadAndInstall,
                      child: _downloading
                          ? Text('正在后台下载 $_downloadPct%...', style: const TextStyle(color: IOSTheme.accentBlue, fontWeight: FontWeight.w600))
                          : const Text('更新 APK（后台下载并安装）', style: TextStyle(color: IOSTheme.accentBlue, fontWeight: FontWeight.w600)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
