import 'package:flutter/cupertino.dart';
import 'package:http/http.dart' as http;
import '../services/api_client.dart';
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
  final String? initialNotice;
  final Future<void> Function(String url, String username, String password) onConnected;
  final Future<void> Function(String url)? onConnectedOIDC;
  final ValueChanged<String>? onServerUrlSaved;

  const ServerSetupScreen({
    super.key,
    this.initialUrl = '',
    this.initialUsername = 'admin',
    this.initialNotice,
    required this.onConnected,
    this.onConnectedOIDC,
    this.onServerUrlSaved,
  });

  @override
  State<ServerSetupScreen> createState() => _ServerSetupScreenState();
}

class _ServerSetupScreenState extends State<ServerSetupScreen> {
  late String _serverUrl;
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _passwordCtrl;
  bool _checking = false;
  bool _showPasswordLogin = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _serverUrl = normalizeServerUrl(widget.initialUrl);
    _usernameCtrl = TextEditingController(text: widget.initialUsername);
    _passwordCtrl = TextEditingController();
    _error = widget.initialNotice;
  }

  @override
  void didUpdateWidget(covariant ServerSetupScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialUrl != widget.initialUrl) {
      _serverUrl = normalizeServerUrl(widget.initialUrl);
    }
    if (oldWidget.initialNotice != widget.initialNotice && widget.initialNotice != null) {
      _error = widget.initialNotice;
    }
  }

  void _openSettings() {
    Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (_) => PreLoginSettingsScreen(
          initialServerUrl: _serverUrl,
          onServerUrlSaved: (saved) {
            setState(() {
              _serverUrl = saved;
              _error = null;
            });
            widget.onServerUrlSaved?.call(saved);
          },
        ),
      ),
    );
  }

  Future<void> _connect() async {
    final uname = _usernameCtrl.text.trim();
    final pwd = _passwordCtrl.text;
    if (uname.isEmpty && pwd.isEmpty) {
      setState(() => _error = IOSTheme.tr('请输入用户名和密码', 'Please enter username and password'));
      return;
    }
    if (uname.isEmpty) {
      setState(() => _error = IOSTheme.tr('请输入用户名', 'Please enter username'));
      return;
    }
    if (pwd.isEmpty) {
      setState(() => _error = IOSTheme.tr('请输入密码', 'Please enter password'));
      return;
    }
    final normalized = normalizeServerUrl(_serverUrl);
    if (normalized.isEmpty) {
      setState(() => _error = IOSTheme.tr('请先设置服务器地址', 'Set server URL first'));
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
        throw Exception('HTTP ${res.statusCode}');
      }
      await widget.onConnected(normalized, uname, pwd);
    } catch (e) {
      setState(() => _error = '${IOSTheme.tr('连接失败', 'Connection failed')}: ${friendlyApiErrorMessage(e)}');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _connectOIDC() async {
    final normalized = normalizeServerUrl(_serverUrl);
    if (normalized.isEmpty) {
      setState(() => _error = IOSTheme.tr('请先设置服务器地址', 'Set server URL first'));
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
        throw Exception('HTTP ${res.statusCode}');
      }
      await widget.onConnectedOIDC!(normalized);
    } catch (e) {
      setState(() => _error = '${IOSTheme.tr('OIDC 登录失败', 'OIDC failed')}: ${friendlyApiErrorMessage(e)}');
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
        Text(label, style: TextStyle(fontSize: 12, color: IOSTheme.textDim, fontWeight: FontWeight.w500)),
        const SizedBox(height: 6),
        CupertinoTextField(
          controller: controller,
          placeholder: placeholder,
          placeholderStyle: TextStyle(color: IOSTheme.textFaint, fontSize: 13),
          style: TextStyle(color: IOSTheme.textPrimary, fontSize: 14),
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

  Widget _topActionPill({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      minSize: 30,
      color: IOSTheme.bgElev,
      borderRadius: BorderRadius.circular(20),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: IOSTheme.textPrimary),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 12, color: IOSTheme.textPrimary, fontWeight: FontWeight.w500)),
        ],
      ),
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
                  child: _topActionPill(
                    icon: CupertinoIcons.gear,
                    label: IOSTheme.tr('设置', 'Settings'),
                    onPressed: _openSettings,
                  ),
                ),
                Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 56, 20, 24),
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
                              color: CupertinoColors.black.withOpacity(IOSTheme.isDark ? 0.38 : 0.1),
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
                            Text(
                              'MyPhoto',
                              style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              IOSTheme.tr('个人云相册', 'Cloud Album'),
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: IOSTheme.textDim, height: 1.4),
                            ),
                            const SizedBox(height: 12),
                            GestureDetector(
                              onTap: _openSettings,
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  color: IOSTheme.bgBase,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: IOSTheme.borderStrong, width: 0.8),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      _serverUrl.isEmpty ? CupertinoIcons.exclamationmark_circle : CupertinoIcons.checkmark_seal_fill,
                                      size: 14,
                                      color: _serverUrl.isEmpty ? IOSTheme.archiveAmber : IOSTheme.okGreen,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _serverUrl.isEmpty
                                            ? IOSTheme.tr('未配置服务器', 'No Server')
                                            : _serverUrl,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                                      ),
                                    ),
                                    Icon(CupertinoIcons.chevron_right, size: 13, color: IOSTheme.textFaint),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            if (widget.onConnectedOIDC != null) ...[
                              SizedBox(
                                width: double.infinity,
                                child: CupertinoButton(
                                  color: IOSTheme.accentBlue,
                                  borderRadius: BorderRadius.circular(8),
                                  padding: const EdgeInsets.symmetric(vertical: 13),
                                  onPressed: _checking ? null : _connectOIDC,
                                  child: _checking && !_showPasswordLogin
                                      ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                                      : Text(
                                          IOSTheme.tr('OIDC 登录', 'OIDC Sign In'),
                                          style: const TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w600, fontSize: 15),
                                        ),
                                ),
                              ),
                              if (!_showPasswordLogin) ...[
                                const SizedBox(height: 10),
                                SizedBox(
                                  width: double.infinity,
                                  child: CupertinoButton(
                                    color: IOSTheme.bgHover,
                                    borderRadius: BorderRadius.circular(8),
                                    padding: const EdgeInsets.symmetric(vertical: 12),
                                    onPressed: _checking ? null : () => setState(() => _showPasswordLogin = true),
                                    child: Text(
                                      IOSTheme.tr('账号登录', 'Account Sign In'),
                                      style: TextStyle(color: IOSTheme.textPrimary, fontWeight: FontWeight.w600, fontSize: 14),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                            if (_showPasswordLogin || widget.onConnectedOIDC == null) ...[
                              if (widget.onConnectedOIDC != null) const SizedBox(height: 14),
                              _fieldBox(
                                label: IOSTheme.tr('用户名', 'Username'),
                                controller: _usernameCtrl,
                                placeholder: IOSTheme.tr('用户名', 'Username'),
                              ),
                              const SizedBox(height: 12),
                              _fieldBox(
                                label: IOSTheme.tr('密码', 'Password'),
                                controller: _passwordCtrl,
                                placeholder: IOSTheme.tr('密码', 'Password'),
                                obscureText: true,
                              ),
                              const SizedBox(height: 14),
                              SizedBox(
                                width: double.infinity,
                                child: CupertinoButton(
                                  color: IOSTheme.accentBlue,
                                  borderRadius: BorderRadius.circular(8),
                                  padding: const EdgeInsets.symmetric(vertical: 13),
                                  onPressed: _checking ? null : _connect,
                                  child: _checking
                                      ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                                      : Text(
                                          IOSTheme.tr('登录', 'Sign In'),
                                          style: const TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w600, fontSize: 15),
                                        ),
                                ),
                              ),
                            ],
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
