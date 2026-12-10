import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'screens/albums_screen.dart';
import 'screens/backup_screen.dart';
import 'screens/gallery_screen.dart';
import 'screens/server_setup_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/transfers_screen.dart';
import 'services/api_client.dart';
import 'services/backup_sync_service.dart';
import 'services/oidc_service.dart';
import 'services/transfer_manager.dart';
import 'theme/ios_theme.dart';

void main() {
  runApp(const MeshImageApp());
}

class MeshImageApp extends StatefulWidget {
  const MeshImageApp({super.key});

  @override
  State<MeshImageApp> createState() => _MeshImageAppState();
}

class _MeshImageAppState extends State<MeshImageApp> with WidgetsBindingObserver {
  static const _keyUrl = 'meshimage_server_url';
  static const _keyUserId = 'meshimage_user_id';
  static const _keyUsername = 'meshimage_username';
  static const _keyToken = 'meshimage_jwt_token';

  bool _loaded = false;
  String? _serverUrl;
  int _userId = 1;
  String _username = 'admin';
  String? _authNotice;
  bool _refreshingSession = false;
  MeshImageApiClient? _api;
  final CupertinoTabController _tabCtrl = CupertinoTabController();
  final List<GlobalKey<NavigatorState>> _tabNavKeys = List.generate(5, (_) => GlobalKey<NavigatorState>());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabCtrl.addListener(_onTabChanged);
    _loadSavedServer();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabCtrl.removeListener(_onTabChanged);
    _tabCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _api != null) {
      _refreshSessionQuietly();
    }
  }

  MeshImageApiClient _createBoundClient(String url, {String token = ''}) {
    return MeshImageApiClient(
      baseUrl: url,
      token: token,
      onUnauthorized: _handleSessionExpired,
      onTokenRefreshed: _persistRefreshedToken,
    );
  }

  Future<void> _persistRefreshedToken(String newToken) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyToken, newToken);
    } catch (_) {}
  }

  Future<void> _handleSessionExpired() async {
    if (_api == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyToken);
    MeshImageApiClient.sharedProfile.value = null;
    if (!mounted) return;
    setState(() {
      _api = null;
      _authNotice = IOSTheme.tr('登录已过期', 'Session expired');
    });
  }

  Future<void> _refreshSessionQuietly() async {
    final client = _api;
    if (client == null || _refreshingSession) return;
    _refreshingSession = true;
    try {
      await client.refreshSession();
    } catch (e) {
      if (isUnauthorizedError(e)) {
        await _handleSessionExpired();
      }
      // Keep current session when offline/network error so cached gallery remains usable.
    } finally {
      _refreshingSession = false;
    }
  }

  void _onTabChanged() {
    if (_api != null) {
      _api!.getMe(notifyUnauthorized: false).catchError((_) => MeshImageApiClient.sharedProfile.value ?? UserProfile(id: _userId, username: _username));
    }
  }

  Future<void> _loadSavedServer() async {
    await IOSTheme.loadPreferences();
    final prefs = await SharedPreferences.getInstance();
    final savedUrl = prefs.getString(_keyUrl);
    final savedUid = prefs.getInt(_keyUserId) ?? 1;
    final savedName = prefs.getString(_keyUsername) ?? 'admin';
    final savedToken = prefs.getString(_keyToken) ?? '';
    setState(() {
      _serverUrl = (savedUrl != null && savedUrl.isNotEmpty) ? savedUrl : null;
      _userId = savedUid;
      _username = savedName;
      if (_serverUrl != null && savedToken.isNotEmpty) {
        _api = _createBoundClient(_serverUrl!, token: savedToken);
        MeshImageApiClient.sharedProfile.value = UserProfile(id: _userId, username: _username);
        TransferManager.instance.ensureInitialized(_api);
      }
      _loaded = true;
    });
    if (_api != null) {
      await _refreshSessionQuietly();
      unawaited(BackupSyncService.instance.bindAndMaybeAutoSync(api: _api!, userId: _userId));
    }
  }

  Future<void> _saveAndConnect(String url, String username, String password) async {
    final api = _createBoundClient(url);
    final res = await api.login(username: username, password: password);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyUrl, url);
    await prefs.setInt(_keyUserId, res.userId);
    await prefs.setString(_keyUsername, username);
    await prefs.setString(_keyToken, res.token);
    MeshImageApiClient.sharedProfile.value = UserProfile(id: res.userId, username: username);
    api.getMe(notifyUnauthorized: false).catchError((_) => MeshImageApiClient.sharedProfile.value!);
    setState(() {
      _serverUrl = url;
      _userId = res.userId;
      _username = username;
      _authNotice = null;
      _api = api;
    });
    unawaited(BackupSyncService.instance.bindAndMaybeAutoSync(api: api, userId: res.userId));
  }

  Future<void> _saveAndConnectOIDC(String url) async {
    final api = _createBoundClient(url);
    final res = await OidcService.authenticate(api);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyUrl, url);
    await prefs.setInt(_keyUserId, res.userId);
    await prefs.setString(_keyUsername, res.username);
    await prefs.setString(_keyToken, res.token);
    MeshImageApiClient.sharedProfile.value = UserProfile(id: res.userId, username: res.username);
    api.getMe(notifyUnauthorized: false).catchError((_) => MeshImageApiClient.sharedProfile.value!);
    setState(() {
      _serverUrl = url;
      _userId = res.userId;
      _username = res.username;
      _authNotice = null;
      _api = api;
    });
    unawaited(BackupSyncService.instance.bindAndMaybeAutoSync(api: api, userId: res.userId));
  }

  Future<void> _saveServerUrlOnly(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyUrl, url);
    setState(() {
      _serverUrl = url.isEmpty ? null : url;
    });
  }

  Future<void> _resetServer() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyToken);
    MeshImageApiClient.sharedProfile.value = null;
    setState(() {
      _authNotice = null;
      _api = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([IOSTheme.darkMode, IOSTheme.isEnglish]),
      builder: (context, _) {
        if (!_loaded) {
          return CupertinoApp(
            theme: IOSTheme.buildTheme(),
            home: const CupertinoPageScaffold(
              child: Center(child: CupertinoActivityIndicator()),
            ),
          );
        }

        if (_api == null) {
          return CupertinoApp(
            title: 'MyPhoto',
            theme: IOSTheme.buildTheme(),
            home: Builder(
              builder: (appCtx) => PopScope(
                canPop: false,
                onPopInvokedWithResult: (didPop, _) async {
                  if (didPop) return;
                  final exit = await _confirmExitApp(appCtx);
                  if (exit) await SystemNavigator.pop();
                },
                child: ServerSetupScreen(
                  initialUrl: _serverUrl ?? '',
                  initialUsername: _username,
                  initialNotice: _authNotice,
                  onConnected: _saveAndConnect,
                  onConnectedOIDC: _saveAndConnectOIDC,
                  onServerUrlSaved: _saveServerUrlOnly,
                ),
              ),
            ),
          );
        }

        return CupertinoApp(
          title: 'MyPhoto',
          theme: IOSTheme.buildTheme(),
          home: Builder(
            builder: (appCtx) => PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) async {
                if (didPop) return;
                final activeNav = _tabNavKeys[_tabCtrl.index].currentState;
                if (activeNav != null && activeNav.canPop()) {
                  await activeNav.maybePop();
                  return;
                }
                final exit = await _confirmExitApp(appCtx);
                if (exit) await SystemNavigator.pop();
              },
              child: ListenableBuilder(
                listenable: TransferManager.instance,
                builder: (context, _) {
                  final activeTransfers = TransferManager.instance.activeCount;
                  return CupertinoTabScaffold(
                controller: _tabCtrl,
                tabBar: CupertinoTabBar(
                  backgroundColor: IOSTheme.barBackground,
                  activeColor: IOSTheme.accentBlue,
                  inactiveColor: IOSTheme.textFaint,
                  border: Border(top: BorderSide(color: IOSTheme.border, width: 0.8)),
                  items: [
                    BottomNavigationBarItem(
                      icon: const Icon(CupertinoIcons.photo_on_rectangle),
                      label: IOSTheme.tr('图片', 'Photos'),
                    ),
                    BottomNavigationBarItem(
                      icon: const Icon(CupertinoIcons.rectangle_stack_fill),
                      label: IOSTheme.tr('相册', 'Albums'),
                    ),
                    BottomNavigationBarItem(
                      icon: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          const Icon(CupertinoIcons.arrow_up_arrow_down_circle),
                          if (activeTransfers > 0)
                            Positioned(
                              right: -8,
                              top: -3,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: IOSTheme.accentBlue,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '$activeTransfers',
                                  style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: CupertinoColors.white),
                                ),
                              ),
                            ),
                        ],
                      ),
                      label: IOSTheme.tr('传输', 'Transfers'),
                    ),
                    BottomNavigationBarItem(
                      icon: const Icon(CupertinoIcons.cloud_upload),
                      label: IOSTheme.tr('备份', 'Backup'),
                    ),
                    BottomNavigationBarItem(
                      icon: const Icon(CupertinoIcons.gear),
                      label: IOSTheme.tr('设置', 'Settings'),
                    ),
                  ],
                ),
                tabBuilder: (context, index) {
                  switch (index) {
                    case 0:
                      return CupertinoTabView(navigatorKey: _tabNavKeys[0], builder: (_) => GalleryScreen(api: _api!, userId: _userId));
                    case 1:
                      return CupertinoTabView(navigatorKey: _tabNavKeys[1], builder: (_) => AlbumsScreen(api: _api!, userId: _userId));
                    case 2:
                      return CupertinoTabView(navigatorKey: _tabNavKeys[2], builder: (_) => TransfersScreen(api: _api!));
                    case 3:
                      return CupertinoTabView(navigatorKey: _tabNavKeys[3], builder: (_) => BackupScreen(api: _api!, userId: _userId));
                    default:
                      return CupertinoTabView(
                        navigatorKey: _tabNavKeys[4],
                        builder: (_) => SettingsScreen(
                          api: _api!,
                          onChangeServer: _resetServer,
                        ),
                      );
                  }
                },
              );
            },
          ),
            ),
          ),
        );
      },
    );
  }

  Future<bool> _confirmExitApp(BuildContext ctx) async {
    final res = await showCupertinoDialog<bool>(
      context: ctx,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('退出应用', 'Exit App')),
        content: Text(IOSTheme.tr('确定要退出 MyPhoto 吗？', 'Are you sure you want to exit MyPhoto?')),
        actions: [
          CupertinoDialogAction(
            child: Text(IOSTheme.tr('取消', 'Cancel')),
            onPressed: () => Navigator.of(dlgCtx).pop(false),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            child: Text(IOSTheme.tr('退出', 'Exit')),
            onPressed: () => Navigator.of(dlgCtx).pop(true),
          ),
        ],
      ),
    );
    return res == true;
  }
}
