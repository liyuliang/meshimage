import 'package:flutter/cupertino.dart';
import 'package:http/http.dart' as http;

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
  final int initialUserId;
  final String initialUsername;
  final Future<void> Function(String url, int userId, String username, String password) onConnected;

  const ServerSetupScreen({
    super.key,
    this.initialUrl = '',
    this.initialUserId = 1,
    this.initialUsername = 'admin',
    required this.onConnected,
  });

  @override
  State<ServerSetupScreen> createState() => _ServerSetupScreenState();
}

class _ServerSetupScreenState extends State<ServerSetupScreen> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _userIdCtrl;
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _passwordCtrl;
  bool _checking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.initialUrl);
    _userIdCtrl = TextEditingController(text: '${widget.initialUserId}');
    _usernameCtrl = TextEditingController(text: widget.initialUsername);
    _passwordCtrl = TextEditingController();
  }

  Future<void> _connect() async {
    final normalized = normalizeServerUrl(_urlCtrl.text);
    if (normalized.isEmpty) {
      setState(() => _error = '请输入控制面服务器 IP 或地址，例如 192.168.1.100:8080');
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
      final uid = int.tryParse(_userIdCtrl.text.trim()) ?? 1;
      final uname = _usernameCtrl.text.trim().isEmpty ? 'admin' : _usernameCtrl.text.trim();
      await widget.onConnected(normalized, uid, uname, _passwordCtrl.text);
    } catch (e) {
      setState(() => _error = '连接失败 ($normalized): $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(
        middle: Text('连接 MeshImage 服务器'),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const SizedBox(height: 12),
            const Icon(CupertinoIcons.cloud, size: 56, color: CupertinoColors.activeBlue),
            const SizedBox(height: 12),
            const Text(
              '请填写控制面服务器地址',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            const Text(
              '支持局域网 IP（自动补全 http:// 与 :8080 端口）或域名',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: CupertinoColors.secondaryLabel),
            ),
            const SizedBox(height: 20),
            CupertinoListSection.insetGrouped(
              header: const Text('服务器与账号'),
              children: [
                CupertinoFormRow(
                  prefix: const Text('服务器'),
                  child: CupertinoTextField(
                    controller: _urlCtrl,
                    placeholder: '192.168.1.100:8080',
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    clearButtonMode: OverlayVisibilityMode.editing,
                  ),
                ),
                CupertinoFormRow(
                  prefix: const Text('用户 ID'),
                  child: CupertinoTextField(
                    controller: _userIdCtrl,
                    keyboardType: TextInputType.number,
                  ),
                ),
                CupertinoFormRow(
                  prefix: const Text('用户名'),
                  child: CupertinoTextField(
                    controller: _usernameCtrl,
                    autocorrect: false,
                  ),
                ),
                CupertinoFormRow(
                  prefix: const Text('密码'),
                  child: CupertinoTextField(
                    controller: _passwordCtrl,
                    obscureText: true,
                    placeholder: '初始密码见服务端日志',
                  ),
                ),
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(_error!, style: const TextStyle(color: CupertinoColors.systemRed, fontSize: 13)),
              ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: CupertinoButton.filled(
                onPressed: _checking ? null : _connect,
                child: _checking
                    ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                    : const Text('测试连通并进入相册'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
