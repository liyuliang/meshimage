import 'package:flutter/cupertino.dart';
import 'package:http/http.dart' as http;
import '../theme/ios_theme.dart';
import 'pre_login_settings_screen.dart';

String normalizeServerUrl(String raw) {
  var v = raw.trim();
  if (v.isEmpty) return '';
  if (!v.startsWith('http://') && !v.startsWith('https://')) {
    v = 'http://$v';
  }
  final uri = Uri.tryParse(v);
  if (uri != null && !uri.hasPort && v.startsWith('http://')) {
    v = '$v:8080';
  }
  return v.replaceAll(RegExp(r'/$'), '');
}

class ServerSetupScreen extends StatefulWidget {
  final String initialUrl;
  final String initialUsername;
  final Future<void> Function(String url, String username, String password) onConnected;
  final Future<void> Function(String url)? onConnectedOIDC;

  const ServerSetupScreen({
    super.key,
    this.initialUrl = '',
    this.initialUsername = 'admin',
    required this.onConnected,
    this.onConnectedOIDC,
  });

  @override
  State<ServerSetupScreen> createState() => _ServerSetupScreenState();
}

class _ServerSetupScreenState extends State<ServerSetupScreen> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _passwordCtrl;
  bool _checking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.initialUrl);
    _usernameCtrl = TextEditingController(text: widget.initialUsername);
    _passwordCtrl = TextEditingController();
  }

  Future<void> _connect() async {
    final normalized = normalizeServerUrl(_urlCtrl.text);
    if (normalized.isEmpty) {
      setState(() => _error = '请输入控制面服务器 IP 或地址，例如 192.168.1.100:8080');
      return;
    }
    final uname = _usernameCtrl.text.trim();
    final pwd = _passwordCtrl.text;
    if (uname.isEmpty) {
      setState(() => _error = '请输入用户名');
      return;
    }
    if (pwd.isEmpty) {
      setState(() => _error = '请输入密码');
      return;
    }
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final res = await http
          .get(Uri.parse('$normalized/healthz'))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode >= 300) {
        throw Exception('服务器返回 HTTP ${res.statusCode}');
      }
      await widget.onConnected(normalized, uname, pwd);
    } catch (e) {
      setState(() => _error = '连接失败 ($normalized): $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _connectOIDC() async {
    final normalized = normalizeServerUrl(_urlCtrl.text);
    if (normalized.isEmpty) {
      setState(() => _error = '请先填写控制面服务器 IP 或地址，例如 192.168.1.100:8080');
      return;
    }
    if (widget.onConnectedOIDC == null) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final res = await http
          .get(Uri.parse('$normalized/healthz'))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode >= 300) {
        throw Exception('服务器返回 HTTP ${res.statusCode}');
      }
      await widget.onConnectedOIDC!(normalized);
    } catch (e) {
      setState(() => _error = 'Logto OIDC 登录失败 ($normalized): $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Widget _fieldBox({
    required String label,
    required TextEditingController controller,
    String? placeholder,
    bool obscureText = false,
    TextInputType? keyboardType,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12, color: IOSTheme.textDim, fontWeight: FontWeight.w500)),
        const SizedBox(height: 6),
        CupertinoTextField(
          controller: controller,
          placeholder: placeholder,
          placeholderStyle: const TextStyle(color: IOSTheme.textFaint, fontSize: 13),
          style: const TextStyle(color: IOSTheme.textPrimary, fontSize: 14),
          obscureText: obscureText,
          keyboardType: keyboardType,
          autocorrect: false,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: IOSTheme.bgBase,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: IOSTheme.borderStrong, width: 1),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      child: Stack(
        children: [
          Positioned(
            top: -120,
            left: 0,
            right: 0,
            height: 320,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment.topCenter,
                    radius: 0.9,
                    colors: [IOSTheme.accentBlue.withOpacity(0.18), IOSTheme.bgBase.withOpacity(0)],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Stack(
              children: [
                Positioned(
                  top: 8,
                  right: 12,
                  child: CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    color: IOSTheme.bgElev,
                    borderRadius: BorderRadius.circular(20),
                    onPressed: () {
                      Navigator.of(context).push(
                        CupertinoPageRoute(
                          builder: (_) => PreLoginSettingsScreen(
                            initialServerUrl: normalizeServerUrl(_urlCtrl.text),
                          ),
                        ),
                      );
                    },
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(CupertinoIcons.gear, size: 17, color: IOSTheme.textPrimary),
                        SizedBox(width: 5),
                        Text('设置', style: TextStyle(fontSize: 13, color: IOSTheme.textPrimary)),
                      ],
                    ),
                  ),
                ),
                Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 52, 20, 24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 400),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(24, 30, 24, 24),
                    decoration: BoxDecoration(
                      color: IOSTheme.bgElev,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: IOSTheme.border, width: 1),
                      boxShadow: [
                        BoxShadow(
                          color: CupertinoColors.black.withOpacity(0.38),
                          blurRadius: 28,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IOSTheme.brandMark(size: 50, radius: 14),
                        const SizedBox(height: 14),
                        const Text(
                          'MeshImage 相册备份',
                          style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          '连接你的分布式云相册控制面（支持局域网 IP 与域名）',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: IOSTheme.textDim, height: 1.4),
                        ),
                        const SizedBox(height: 22),
                        _fieldBox(
                          label: '服务器地址',
                          controller: _urlCtrl,
                          placeholder: '192.168.1.100:8080',
                          keyboardType: TextInputType.url,
                        ),
                        const SizedBox(height: 14),
                        _fieldBox(
                          label: '用户名',
                          controller: _usernameCtrl,
                          placeholder: 'admin 或普通用户名',
                        ),
                        const SizedBox(height: 14),
                        _fieldBox(
                          label: '密码',
                          controller: _passwordCtrl,
                          placeholder: '请输入账号密码',
                          obscureText: true,
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: IOSTheme.dangerRed.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: IOSTheme.dangerRed.withOpacity(0.4)),
                            ),
                            child: Text(
                              _error!,
                              style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 12),
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          child: CupertinoButton(
                            color: IOSTheme.accentBlue,
                            borderRadius: BorderRadius.circular(8),
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            onPressed: _checking ? null : _connect,
                            child: _checking
                                ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                                : const Text(
                                    '测试连通并进入相册',
                                    style: TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w600, fontSize: 15),
                                  ),
                          ),
                        ),
                        if (widget.onConnectedOIDC != null) ...[
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: CupertinoButton(
                              color: IOSTheme.bgHover,
                              borderRadius: BorderRadius.circular(8),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              onPressed: _checking ? null : _connectOIDC,
                              child: const Text(
                                '使用 Logto OIDC 登录',
                                style: TextStyle(color: IOSTheme.textPrimary, fontWeight: FontWeight.w600, fontSize: 14),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Logto Redirect URI: meshimage://oidc-callback',
                            style: TextStyle(fontSize: 11, color: IOSTheme.textFaint),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
